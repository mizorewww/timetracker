// What `tt` runs scripts and commands in. The app sends a projection of every
// business table (`db` + `trash`), scripts mutate `db` directly or through
// views, and `finish()` diffs initial vs final rows into `{table, id, before, after}`.
(function (json, uuid, deterministicID) {
  "use strict"

  const parsed = JSON.parse(json)
  const state = parsed && Object.hasOwn(parsed, "state") ? parsed.state : parsed
  const fail = msg => { throw new Error(msg) }
  const copy = v => v == null ? null : (typeof v === "string" || typeof v === "boolean" || (typeof v === "number" && Number.isFinite(v))) ? v : JSON.parse(JSON.stringify(v))
  const copyRow = r => { const out = {}; for (const k in r) out[k] = copy(r[k]); return out }
  const same = (a, b) => a === b || (a != null && b != null && typeof a === "object" && typeof b === "object" && JSON.stringify(a) === JSON.stringify(b))
  const readOnly = (obj, name, get, enumerable = true, configurable = false) =>
    Object.defineProperty(obj, name, { get, enumerable, configurable })
  const rw = (obj, name, get, set, configurable = false) =>
    Object.defineProperty(obj, name, { get, set, enumerable: true, configurable })
  function sealView(v, label) {
    const desc = Object.getOwnPropertyDescriptors(v)
    const writable = Object.entries(desc).filter(([, d]) => d.set).map(([k]) => k)
    const ro = new Set(Object.entries(desc).filter(([, d]) => !d.set).map(([k]) => k))
    return new Proxy(Object.seal(v), {
      set(target, prop, value, receiver) {
        if (typeof prop === "string") {
          if (ro.has(prop)) fail(`${label}.${prop}: read-only field. Writable fields: ${writable.join(", ")}`)
          if (!Object.hasOwn(target, prop)) fail(`${label}.${prop}: unknown field. Writable fields: ${writable.join(", ")}`)
        }
        return Reflect.set(target, prop, value, receiver)
      },
    })
  }
  const text = (v, f) => typeof v === "string" ? v : fail(`${f}: expected text`)
  const flag = (v, f) => typeof v === "boolean" ? v : fail(`${f}: expected true or false`)
  const checkFields = (obj, allowed, what) => {
    if (!obj || typeof obj !== "object" || Array.isArray(obj)) fail(`${what}: expected an object`)
    for (const k of Object.keys(obj)) if (!allowed.includes(k)) fail(`${what}: unknown field "${k}". Fields: ${allowed.join(", ")}`)
  }

  // MARK: Dates (unified input parsing & local ISO-8601 output with offset and ms)

  const pad = n => String(n).padStart(2, "0")
  function localISO(date) {
    const off = -date.getTimezoneOffset(), size = Math.abs(off)
    const local = new Date(date.getTime() + off * 60000).toISOString().slice(0, 23)
    return `${local}${off < 0 ? "-" : "+"}${pad(Math.floor(size / 60))}:${pad(size % 60)}`
  }
  const todayDayKey = () => { const d = new Date(); return `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}` }
  function parseDate(v, f, dayMode = "start") {
    if (v == null) return null
    if (v instanceof Date) { if (isNaN(v)) fail(`${f}: not a date: ${v}`); return v }
    if (typeof v !== "string") fail(`${f}: not a date: ${v}`)
    const s = v.trim()
    let m = /^(\d{4})-(\d\d)-(\d\d)$/.exec(s)
    if (m) {
      const y = +m[1], mo = +m[2], day = +m[3]
      const check = new Date(y, mo - 1, day, 0, 0, 0, 0)
      if (check.getFullYear() !== y || check.getMonth() !== mo - 1 || check.getDate() !== day) fail(`${f}: not a date: ${v}`)
      if (dayMode === "due") return new Date(y, mo - 1, day, 23, 59, 0, 0)
      if (dayMode === "end") return new Date(y, mo - 1, day + 1, 0, 0, 0, 0)
      return check
    }
    m = /^(\d{4})-(\d\d)-(\d\d)[T ](\d\d):(\d\d)(?::(\d\d)(?:\.(\d{1,9}))?)?$/.exec(s)
    if (m) {
      const y = +m[1], mo = +m[2], day = +m[3], h = +m[4], mi = +m[5], sec = +(m[6] ?? 0)
      const ms = m[7] ? +m[7].slice(0, 3).padEnd(3, "0") : 0
      const d = new Date(y, mo - 1, day, h, mi, sec, ms)
      if (d.getFullYear() !== y || d.getMonth() !== mo - 1 || d.getDate() !== day || d.getHours() !== h || d.getMinutes() !== mi || d.getSeconds() !== sec) {
        fail(`${f}: not a date: ${v}`)
      }
      return d
    }
    if (/^\d{4}-\d\d-\d\d[T ]\d\d:\d\d(?::\d\d(?:\.\d+)?)?(?:[Zz]|[+-]\d\d:?\d\d)$/.test(s)) {
      const norm = s.replace(" ", "T").replace(/([+-]\d\d)(\d\d)$/, "$1:$2")
      const d = new Date(norm)
      if (!isNaN(d)) return d
    }
    fail(`${f}: not a date: ${v}`)
  }
  const formatDate = (v, f, dayMode = "start") => { const d = parseDate(v, f, dayMode); return d ? localISO(d) : null }
  const parseDueDate = v => formatDate(v, "dueAt", "due")
  const parseTimestampISO = (v, f, dayMode = "start") => formatDate(v, f, dayMode)
  const sameDate = (a, b) => a === b || (typeof a === "string" && typeof b === "string" && Date.parse(a) === Date.parse(b))

  // MARK: Raw database tables (`db` and `trash`)

  const schemaList = state?.schema ?? []
  const originalDB = new Map(), originalTrash = new Map(), originalIDByObject = new WeakMap()
  const db = {}, trash = {}

  for (const s of schemaList) {
    const active = state.db[s.name] ?? [], trashed = state.trash[s.name] ?? []
    const oA = new Map(), oT = new Map()
    for (const r of active) { oA.set(r.id, copyRow(r)); originalIDByObject.set(r, { table: s.name, id: r.id }) }
    for (const r of trashed) { oT.set(r.id, copyRow(r)); originalIDByObject.set(r, { table: s.name, id: r.id }) }
    originalDB.set(s.name, oA); originalTrash.set(s.name, oT)
    db[s.name] = active; trash[s.name] = trashed
  }
  Object.seal(db); Object.seal(trash)

  function assignID(table, row) {
    if (table === "taskQuantityGoals" && typeof row.taskID === "string") return deterministicID(table, row.taskID, "")
    if (table === "taskRecurrenceRules" && typeof row.templateTaskID === "string") return deterministicID(table, row.templateTaskID, "")
    if (table === "taskRecurrenceOccurrences" && typeof row.ruleID === "string" && typeof row.occurrenceDayKey === "string") {
      return deterministicID(table, row.ruleID, row.occurrenceDayKey)
    }
    return uuid()
  }

  // MARK: Live views over `db`

  const SORT_STEP = 10
  const idMap = rows => new Map((rows ?? []).map(r => [r.id, r]))
  const byID = (rows, id, map) => map ? map.get(id) : rows?.find(r => r.id === id)
  const nextSortOrder = rows => rows.reduce((m, r) => (typeof r.sortOrder === "number" && r.sortOrder > m ? r.sortOrder : m), 0) + SORT_STEP

  function lineageRows(row, taskMap) {
    const line = [], seen = new Set()
    for (let cur = row; cur && !seen.has(cur.id); cur = cur.parentID ? byID(db.tasks, cur.parentID, taskMap) : undefined) {
      seen.add(cur.id); line.push(cur)
    }
    return line
  }
  const pathOfRow = (row, taskMap) => lineageRows(row, taskMap).map(r => r.title).reverse().join(" / ")

  function subtreeTaskIDs(rootID) {
    const children = new Map()
    for (const r of db.tasks ?? []) if (r.parentID) {
      const list = children.get(r.parentID)
      if (list) list.push(r.id); else children.set(r.parentID, [r.id])
    }
    const ids = new Set([rootID]), stack = [rootID]
    while (stack.length) for (const id of children.get(stack.pop()) ?? []) if (!ids.has(id)) { ids.add(id); stack.push(id) }
    return ids
  }

  function makeLiveListProxy(readItems, writeItems) {
    const target = []
    const refresh = () => { target.splice(0, target.length, ...readItems()); return target }
    const mutating = new Set(["push", "pop", "shift", "unshift", "splice", "reverse", "sort"])
    const proxy = new Proxy(target, {
      get(_, prop) {
        if (typeof prop === "string" && mutating.has(prop)) {
          return (...args) => {
            const list = [...readItems()]
            const res = list[prop](...args)
            writeItems(list); refresh()
            return prop === "reverse" || prop === "sort" ? proxy : res
          }
        }
        refresh()
        const v = Reflect.get(target, prop, target)
        return typeof v === "function" ? v.bind(target) : v
      },
      set(_, prop, value) { const list = [...readItems()]; list[prop] = value; writeItems(list); refresh(); return true },
      deleteProperty(_, prop) { const list = [...readItems()]; delete list[prop]; writeItems(list.filter((_, i) => i in list)); refresh(); return true },
      has(_, prop) { refresh(); return Reflect.has(target, prop) },
      ownKeys() { refresh(); return Reflect.ownKeys(target) },
      getOwnPropertyDescriptor(_, prop) { refresh(); return Reflect.getOwnPropertyDescriptor(target, prop) },
    })
    return proxy
  }

  function makeGoalView(row) {
    const v = {}
    rw(v, "targetAmount", () => row.targetAmount, n => { if (!Number.isInteger(n)) fail("goal.targetAmount: expected a whole number"); row.targetAmount = n })
    rw(v, "unitLabel", () => row.unitLabel, s => { row.unitLabel = text(s, "goal.unitLabel") })
    return sealView(v, "goal")
  }

  const checklistRowByView = new WeakMap()
  function makeChecklistItemView(row) {
    const v = {}
    readOnly(v, "id", () => row.id)
    rw(v, "title", () => row.title, s => { row.title = text(s, "checklist item title") })
    rw(v, "done", () => Boolean(row.isCompleted), b => {
      const next = flag(b, "done")
      if (Boolean(row.isCompleted) !== next) { row.isCompleted = next; row.completedAt = next ? localISO(new Date()) : null }
    })
    const proxy = sealView(v, "checklistItem")
    checklistRowByView.set(proxy, row)
    return proxy
  }

  const sortedChecklistRows = taskID => {
    const rows = (db.checklistItems ?? []).filter(r => r.taskID === taskID)
    if (new Set(rows.map(r => r.id)).size !== rows.length) return rows
    return rows.sort((a, b) => (a.sortOrder - b.sortOrder) || String(a.id).localeCompare(String(b.id)))
  }

  function replaceTaskChecklist(taskID, items) {
    if (!Array.isArray(items)) fail("checklist: expected an array")
    const prev = sortedChecklistRows(taskID), prevIDs = prev.map(r => r.id), prevByID = idMap(prev)
    const origChecklist = originalDB.get("checklistItems")
    let order = nextSortOrder(prev)
    const resolved = items.map(item => {
      if (typeof item === "string") { const r = { id: uuid(), taskID, title: item, isCompleted: false, sortOrder: order, completedAt: null }; order += SORT_STEP; return r }
      if (!item || typeof item !== "object" || Array.isArray(item)) fail("checklist item: expected an object or string")
      const backed = checklistRowByView.get(item)
      if (backed && backed.taskID === taskID) return backed
      if (typeof item.id === "string") { const existing = prevByID.get(item.id); if (existing) return existing }
      checkFields(item, ["id", "title", "done"], "checklist item")
      const done = flag(item.done ?? false, "done")
      const id = typeof item.id === "string" ? item.id : uuid()
      const orig = origChecklist?.get(id)
      const r = orig
        ? { ...copyRow(orig), taskID, title: text(item.title, "checklist item title"), isCompleted: done, sortOrder: order, completedAt: done ? (orig.completedAt ?? localISO(new Date())) : null }
        : { id, taskID, title: text(item.title, "checklist item title"), isCompleted: done, sortOrder: order, completedAt: done ? localISO(new Date()) : null }
      order += SORT_STEP
      return r
    })
    const nextIDs = new Set(resolved.map(r => r.id))
    const hadDup = prevByID.size !== prev.length, hasDup = nextIDs.size !== resolved.length
    if (!hasDup) {
      const keptPrev = prevIDs.filter(id => nextIDs.has(id))
      const keptNext = resolved.filter(r => prevByID.has(r.id)).map(r => r.id)
      const reordered = hadDup || keptPrev.length !== keptNext.length || keptPrev.some((id, i) => id !== keptNext[i])
        || resolved.some((r, i) => i > 0 && r.sortOrder <= resolved[i - 1].sortOrder)
      if (reordered) resolved.forEach((r, i) => { r.sortOrder = (i + 1) * SORT_STEP })
    }
    db.checklistItems = db.checklistItems.filter(r => r.taskID !== taskID).concat(resolved)
  }

  function makeTaskView(row) {
    const v = {}
    readOnly(v, "id", () => row.id)
    readOnly(v, "path", () => pathOfRow(row))
    readOnly(v, "category", () => {
      const root = lineageRows(row).at(-1)
      const a = (db.taskCategoryAssignments ?? []).find(x => x.taskID === root.id)
      return a ? (byID(db.taskCategories, a.categoryID)?.title ?? null) : null
    })
    readOnly(v, "isDailyOccurrence", () => (db.taskRecurrenceOccurrences ?? []).some(o => o.generatedTaskID === row.id))
    readOnly(v, "children", () => (db.tasks ?? []).filter(t => t.parentID === row.id).map(makeTaskView), false)
    rw(v, "title", () => row.title, s => { row.title = text(s, "title") })
    rw(v, "notes", () => row.notes ?? "", s => { row.notes = (s == null || s === "") ? null : text(s, "notes") })
    rw(v, "parentID", () => row.parentID, val => {
      const next = val ?? null
      if (next !== null && typeof next !== "string") fail("parentID: expected an ID or null")
      if (row.parentID === null && next !== null) db.taskCategoryAssignments = db.taskCategoryAssignments.filter(a => a.taskID !== row.id)
      row.parentID = next
    })
    rw(v, "categoryID",
      () => row.parentID !== null ? null : ((db.taskCategoryAssignments ?? []).find(a => a.taskID === row.id)?.categoryID ?? null),
      val => {
        const next = val ?? null
        if (next !== null && typeof next !== "string") fail("categoryID: expected an ID or null")
        const existing = db.taskCategoryAssignments.find(a => a.taskID === row.id)
        if (next === null) { if (existing) db.taskCategoryAssignments = db.taskCategoryAssignments.filter(a => a.taskID !== row.id) }
        else if (existing) existing.categoryID = next
        else db.taskCategoryAssignments.push({ id: uuid(), taskID: row.id, categoryID: next })
      }
    )
    rw(v, "estimatedMinutes",
      () => row.estimatedSeconds == null ? null : Math.round(row.estimatedSeconds / 60),
      val => {
        if (val == null) { row.estimatedSeconds = null; return }
        if (!Number.isInteger(val)) fail("estimatedMinutes: expected whole minutes or null")
        row.estimatedSeconds = val === 0 ? null : val * 60
      }
    )
    rw(v, "dueAt", () => row.dueAt, val => { row.dueAt = parseDueDate(val) })
    rw(v, "archived", () => row.archivedAt !== null, val => {
      if (flag(val, "archived")) { if (row.archivedAt === null) row.archivedAt = localISO(new Date()) }
      else row.archivedAt = null
    })
    rw(v, "goal",
      () => { const g = (db.taskQuantityGoals ?? []).find(x => x.taskID === row.id); return g ? makeGoalView(g) : null },
      val => {
        if (val == null) { db.taskQuantityGoals = db.taskQuantityGoals.filter(g => g.taskID !== row.id); return }
        checkFields(val, ["targetAmount", "unitLabel"], "goal")
        if (!Number.isInteger(val.targetAmount)) fail("goal.targetAmount: expected a whole number")
        const unitLabel = text(val.unitLabel, "goal.unitLabel")
        const existing = db.taskQuantityGoals.find(g => g.taskID === row.id)
        if (existing) { existing.targetAmount = val.targetAmount; existing.unitLabel = unitLabel; return }
        const goalID = deterministicID("taskQuantityGoals", row.id, "")
        const trashed = (trash.taskQuantityGoals ?? []).find(g => g.id === goalID)
        if (trashed) { trashed.targetAmount = val.targetAmount; trashed.unitLabel = unitLabel; db.taskQuantityGoals.push(trashed) }
        else db.taskQuantityGoals.push({ id: goalID, taskID: row.id, targetAmount: val.targetAmount, unitLabel })
      }
    )
    rw(v, "daily",
      () => (db.taskRecurrenceRules ?? []).find(r => r.templateTaskID === row.id)?.isEnabled === true,
      val => {
        const next = flag(val, "daily")
        const existing = db.taskRecurrenceRules.find(r => r.templateTaskID === row.id)
        if (existing) { existing.isEnabled = next; return }
        if (!next) return
        const ruleID = deterministicID("taskRecurrenceRules", row.id, "")
        const trashed = (trash.taskRecurrenceRules ?? []).find(r => r.id === ruleID)
        if (trashed) { trashed.isEnabled = true; db.taskRecurrenceRules.push(trashed) }
        else db.taskRecurrenceRules.push({
          id: ruleID, templateTaskID: row.id, cadence: "daily",
          startDayKey: todayDayKey(), timeZoneIdentifier: state?.timeZoneIdentifier ?? "UTC", isEnabled: true,
        })
      }
    )
    rw(v, "checklist",
      () => makeLiveListProxy(() => sortedChecklistRows(row.id).map(makeChecklistItemView), items => replaceTaskChecklist(row.id, items)),
      val => replaceTaskChecklist(row.id, val)
    )
    return sealView(v, "task")
  }

  function makeCategoryView(row) {
    const v = {}
    readOnly(v, "id", () => row.id)
    rw(v, "title", () => row.title, s => { row.title = text(s, "category title") })
    return sealView(v, "category")
  }

  function makeInboxItemView(row) {
    const v = {}
    readOnly(v, "id", () => row.id)
    rw(v, "title", () => row.title, s => { row.title = text(s, "inbox item") })
    rw(v, "done", () => Boolean(row.isCompleted), b => {
      const next = flag(b, "done")
      if (Boolean(row.isCompleted) !== next) { row.isCompleted = next; row.completedAt = next ? localISO(new Date()) : null }
    })
    return sealView(v, "inboxItem")
  }

  function makeHistoryEntry(seg, sessionMap, taskMap, fromMs = null, toMs = null) {
    const v = {}
    readOnly(v, "id", () => seg.id)
    readOnly(v, "sessionID", () => seg.sessionID)
    rw(v, "taskID", () => seg.taskID, val => {
      const next = text(val, "taskID")
      if (next === seg.taskID) return
      const session = byID(db.sessions, seg.sessionID, sessionMap)
      const siblings = (db.segments ?? []).filter(s => s.sessionID === seg.sessionID && s.id !== seg.id)
      const title = byID(db.tasks, next, taskMap)?.title ?? null
      if (siblings.length) {
        const sid = uuid()
        const created = { id: sid, taskID: next, titleSnapshot: title, source: seg.source, startedAt: seg.startedAt, endedAt: seg.endedAt, note: null }
        db.sessions.push(created); sessionMap?.set(sid, created)
        seg.sessionID = sid; seg.taskID = next
      } else {
        seg.taskID = next
        if (session) { session.taskID = next; if (title !== null) session.titleSnapshot = title }
      }
    })
    readOnly(v, "path", () => { const t = byID(db.tasks, seg.taskID, taskMap); return t ? pathOfRow(t, taskMap) : (byID(db.sessions, seg.sessionID, sessionMap)?.titleSnapshot ?? "") })
    rw(v, "startedAt", () => seg.startedAt, val => { seg.startedAt = parseTimestampISO(val, "startedAt") })
    rw(v, "endedAt", () => seg.endedAt, val => { seg.endedAt = val == null ? null : parseTimestampISO(val, "endedAt") })
    readOnly(v, "minutes", () => {
      const start = Date.parse(seg.startedAt), end = seg.endedAt ? Date.parse(seg.endedAt) : Date.now()
      const lo = fromMs !== null ? Math.max(start, fromMs) : start
      const hi = toMs !== null ? Math.min(end, toMs) : end
      return Math.round(Math.max(0, hi - lo) / 6000) / 10
    })
    readOnly(v, "source", () => seg.source)
    rw(v, "note", () => byID(db.sessions, seg.sessionID, sessionMap)?.note ?? null, val => {
      const session = byID(db.sessions, seg.sessionID, sessionMap)
      if (!session) fail(`history entry ${seg.id}: owning session ${seg.sessionID} not found`)
      session.note = (val == null || val === "") ? null : text(val, "note")
    })
    return sealView(v, "history")
  }

  // MARK: Quick Start & Script Globals

  function readQuickStart() {
    const p = (db.syncedPreferences ?? []).find(x => x.key === "QuickStartTaskIDs")
    return Array.isArray(p?.value) ? [...p.value] : []
  }
  function writeQuickStart(ids) {
    if (!Array.isArray(ids)) fail("quickStart: expected an array of task IDs")
    const cleaned = ids.map(id => text(id, "quickStart taskID"))
    const existing = db.syncedPreferences.find(x => x.key === "QuickStartTaskIDs")
    if (existing) { existing.value = cleaned; return }
    const trashed = (trash.syncedPreferences ?? []).find(x => x.key === "QuickStartTaskIDs")
    if (trashed) { trashed.value = cleaned; db.syncedPreferences.push(trashed) }
    else db.syncedPreferences.push({ id: uuid(), key: "QuickStartTaskIDs", value: cleaned })
  }
  const quickStartProxy = makeLiveListProxy(readQuickStart, writeQuickStart)

  const starts = [], stops = [], logs = []
  const currentTimers = () => {
    const open = (db.segments ?? []).filter(s => s.endedAt === null)
    if (!open.length) return []
    const sessionMap = idMap(db.sessions), taskMap = idMap(db.tasks)
    return open
      .filter(s => sessionMap.has(s.sessionID) && taskMap.has(s.taskID))
      .sort((a, b) => (Date.parse(a.startedAt) - Date.parse(b.startedAt)) || a.id.localeCompare(b.id))
      .map(s => Object.freeze({ id: s.id, taskID: s.taskID, path: pathOfRow(taskMap.get(s.taskID), taskMap), startedAt: s.startedAt }))
  }

  const listed = (ms, name) => ms.slice(0, 8).map(e => `${e.id} ${name(e)}`).join("; ")
  function find(ref, all, what, name) {
    if (ref && typeof ref === "object") ref = ref.id
    const wanted = String(ref ?? "").trim().toLowerCase()
    if (!wanted) fail(`${what}: expected an ID, a path or a title`)
    for (const test of [
      e => e.id.toLowerCase() === wanted,
      e => name(e).toLowerCase() === wanted,
      e => e.title.toLowerCase() === wanted,
      e => wanted.length >= 4 && e.id.toLowerCase().startsWith(wanted),
    ]) {
      let m = all.filter(test)
      const cur = m.filter(e => !e.archived)
      if (cur.length) m = cur
      if (m.length === 1) return m[0]
      if (m.length) fail(`"${ref}" matches several ${what}: ${listed(m, name)}`)
    }
    const near = all.filter(e => !e.archived && name(e).toLowerCase().includes(wanted))
    return fail(`"${ref}" matches no ${what}` + (near.length ? `. Similar: ${listed(near, name)}` : ""))
  }

  const task = ref => { const map = idMap(db.tasks); return find(ref, (db.tasks ?? []).map(makeTaskView), "tasks", e => pathOfRow(map.get(e.id), map)) }
  const category = ref => find(ref, (db.taskCategories ?? []).map(makeCategoryView), "categories", e => e.title)

  function addTask(values) {
    const order = ["title", "parentID", "categoryID", "notes", "estimatedMinutes", "dueAt", "goal", "daily", "checklist", "archived"]
    checkFields(values, order, "addTask")
    const siblings = (db.tasks ?? []).filter(r => r.parentID === (values.parentID ?? null))
    const row = { id: uuid(), title: "", parentID: null, sortOrder: nextSortOrder(siblings), colorHex: null, iconName: null, estimatedSeconds: null, dueAt: null, notes: null, archivedAt: null }
    db.tasks.push(row)
    const view = makeTaskView(row)
    for (const k of order) if (Object.hasOwn(values, k) && values[k] !== undefined) view[k] = values[k]
    return view
  }
  function addCategory(values) {
    checkFields(values, ["title"], "addCategory")
    const row = { id: uuid(), title: text(values.title, "category title"), colorHex: null, iconName: null, includesInForecast: true, sortOrder: nextSortOrder(db.taskCategories ?? []) }
    db.taskCategories.push(row)
    return makeCategoryView(row)
  }
  function addInboxItem(title) {
    const row = { id: uuid(), title: text(title, "inbox item"), notes: null, isCompleted: false, sortOrder: nextSortOrder((db.inboxItems ?? []).filter(i => !i.isCompleted)), completedAt: null }
    db.inboxItems.push(row)
    return makeInboxItemView(row)
  }
  function addHistory(values) {
    checkFields(values, ["task", "from", "to", "note"], "addHistory")
    if (values.task == null) fail("addHistory: task is required")
    if (values.from == null) fail("addHistory: from is required")
    if (values.to == null) fail("addHistory: to is required")
    const t = task(values.task)
    const startedAt = parseTimestampISO(values.from, "from", "start")
    const endedAt = parseTimestampISO(values.to, "to", "end")
    const note = (values.note == null || values.note === "") ? null : text(values.note, "note")
    const sid = uuid(), seg = { id: uuid(), sessionID: sid, taskID: t.id, startedAt, endedAt, source: "manual" }
    db.sessions.push({ id: sid, taskID: t.id, titleSnapshot: t.title, source: "manual", startedAt, endedAt, note })
    db.segments.push(seg)
    return makeHistoryEntry(seg)
  }
  function restore(ref) {
    if (ref && typeof ref === "object") ref = ref.id
    const wanted = String(ref ?? "").trim().toLowerCase()
    if (!wanted) fail("restore: expected an ID from trash")
    const allTrashed = schemaList.flatMap(s => (trash[s.name] ?? []).map(row => ({ table: s.name, row })))
    let hits = allTrashed.filter(x => x.row.id.toLowerCase() === wanted)
    if (!hits.length && wanted.length >= 4) hits = allTrashed.filter(x => x.row.id.toLowerCase().startsWith(wanted))
    if (hits.length !== 1) fail(hits.length ? `"${ref}" matches several trashed rows: ${hits.slice(0, 8).map(h => `${h.table} ${h.row.id}`).join("; ")}` : `"${ref}" matches nothing in trash`)
    const { table: rootTable, row: root } = hits[0]
    const rootMs = root.deletedAt ? Date.parse(root.deletedAt) : NaN
    const sameDelete = r => r.deletedAt && Number.isFinite(rootMs) && Math.abs(Date.parse(r.deletedAt) - rootMs) <= 100
    const liveIDs = tbl => new Set((db[tbl] ?? []).map(r => r.id))
    const bring = (tbl, match) => {
      const moved = [], keep = [], live = liveIDs(tbl)
      for (const r of trash[tbl] ?? []) {
        if (match(r) && !live.has(r.id)) { db[tbl].push(r); live.add(r.id); moved.push(r) }
        else keep.push(r)
      }
      trash[tbl] = keep
      return moved
    }
    bring(rootTable, r => r.id === root.id)
    if (rootTable === "tasks") {
      const restoredTasks = new Set([root.id])
      for (let grew = true; grew;) {
        grew = false
        for (const r of bring("tasks", r => sameDelete(r) && r.parentID && restoredTasks.has(r.parentID))) { restoredTasks.add(r.id); grew = true }
      }
      const liveCats = liveIDs("taskCategories"), assignedTasks = new Set((db.taskCategoryAssignments ?? []).map(a => a.taskID))
      bring("taskCategoryAssignments", r => sameDelete(r) && restoredTasks.has(r.taskID) && liveCats.has(r.categoryID) && !assignedTasks.has(r.taskID))
      const items = bring("checklistItems", r => sameDelete(r) && restoredTasks.has(r.taskID))
      if (items.length) {
        const itemIDs = new Set(items.map(i => i.id)), visItems = new Set((db.checklistItemVisuals ?? []).map(v => v.checklistItemID))
        bring("checklistItemVisuals", r => sameDelete(r) && itemIDs.has(r.checklistItemID) && !visItems.has(r.checklistItemID))
      }
      const goalTasks = new Set((db.taskQuantityGoals ?? []).map(g => g.taskID))
      bring("taskQuantityGoals", r => sameDelete(r) && restoredTasks.has(r.taskID) && !goalTasks.has(r.taskID))
      const liveGoals = liveIDs("taskQuantityGoals")
      bring("taskQuantityEntries", r => sameDelete(r) && restoredTasks.has(r.taskID) && liveGoals.has(r.quantityGoalID))
      const ruleTasks = new Set((db.taskRecurrenceRules ?? []).map(r => r.templateTaskID))
      bring("taskRecurrenceRules", r => sameDelete(r) && restoredTasks.has(r.templateTaskID) && !ruleTasks.has(r.templateTaskID))
      const liveRules = liveIDs("taskRecurrenceRules"), liveTasks = liveIDs("tasks")
      const occKeys = new Set((db.taskRecurrenceOccurrences ?? []).map(o => `${o.ruleID}|${o.occurrenceDayKey}`))
      bring("taskRecurrenceOccurrences", r => sameDelete(r) && (restoredTasks.has(r.templateTaskID) || restoredTasks.has(r.generatedTaskID))
        && liveRules.has(r.ruleID) && liveTasks.has(r.templateTaskID) && liveTasks.has(r.generatedTaskID) && !occKeys.has(`${r.ruleID}|${r.occurrenceDayKey}`))
      bring("sessions", r => sameDelete(r) && restoredTasks.has(r.taskID))
      const liveSessions = liveIDs("sessions")
      bring("segments", r => sameDelete(r) && restoredTasks.has(r.taskID) && liveSessions.has(r.sessionID))
      bring("pomodoroRuns", r => sameDelete(r) && restoredTasks.has(r.taskID) && (r.sessionID == null || liveSessions.has(r.sessionID)))
    } else if (rootTable === "taskCategories") {
      const liveTasks = liveIDs("tasks"), assignedTasks = new Set((db.taskCategoryAssignments ?? []).map(a => a.taskID))
      bring("taskCategoryAssignments", r => sameDelete(r) && r.categoryID === root.id && liveTasks.has(r.taskID) && !assignedTasks.has(r.taskID))
    } else if (rootTable === "checklistItems") {
      const visItems = new Set((db.checklistItemVisuals ?? []).map(v => v.checklistItemID))
      bring("checklistItemVisuals", r => sameDelete(r) && r.checklistItemID === root.id && !visItems.has(r.checklistItemID))
    } else if (rootTable === "sessions") {
      bring("segments", r => sameDelete(r) && r.sessionID === root.id)
      bring("pomodoroRuns", r => sameDelete(r) && r.sessionID === root.id)
    } else if (rootTable === "segments") {
      if (!liveIDs("sessions").has(root.sessionID)) {
        const s = bring("sessions", r => sameDelete(r) && r.id === root.sessionID)
        if (s.length) bring("pomodoroRuns", r => sameDelete(r) && r.sessionID === root.sessionID)
      }
    } else if (rootTable === "taskRecurrenceRules") {
      const liveTasks = liveIDs("tasks"), occKeys = new Set((db.taskRecurrenceOccurrences ?? []).map(o => `${o.ruleID}|${o.occurrenceDayKey}`))
      bring("taskRecurrenceOccurrences", r => sameDelete(r) && r.ruleID === root.id && liveTasks.has(r.templateTaskID) && liveTasks.has(r.generatedTaskID) && !occKeys.has(`${r.ruleID}|${r.occurrenceDayKey}`))
    } else if (rootTable === "taskQuantityGoals") {
      const liveTasks = liveIDs("tasks")
      bring("taskQuantityEntries", r => sameDelete(r) && r.quantityGoalID === root.id && liveTasks.has(r.taskID))
    }
    return root
  }
  const start = ref => { starts.push(task(ref).id) }
  function stop(ref, note) {
    const { id, path } = task(ref)
    let running = currentTimers().filter(t => t.taskID === id)
    if (!running.length) {
      const occIDs = new Set((db.taskRecurrenceOccurrences ?? []).filter(o => o.templateTaskID === id).map(o => o.generatedTaskID))
      if (occIDs.size) running = currentTimers().filter(t => occIDs.has(t.taskID))
    }
    if (!running.length) fail(`No timer is running for "${path}"`)
    const stopNote = note == null ? null : text(note, "note")
    for (const t of running) stops.push({ segmentID: t.id, note: stopNote })
  }
  const stopAll = () => { for (const t of currentTimers()) stops.push({ segmentID: t.id, note: null }) }

  function history(options = {}) {
    checkFields(options, ["from", "to", "task"], "history")
    const fromMs = options.from != null ? parseDate(options.from, "from", "start").getTime() : null
    const toMs = options.to != null ? parseDate(options.to, "to", "end").getTime() : null
    if (fromMs !== null && toMs !== null && toMs <= fromMs) return Object.freeze([])
    const allowed = options.task != null ? subtreeTaskIDs(task(options.task).id) : null
    const nowMs = Date.now(), matched = []
    for (const s of db.segments ?? []) {
      if (allowed && !allowed.has(s.taskID)) continue
      const startMs = Date.parse(s.startedAt), endMs = s.endedAt ? Date.parse(s.endedAt) : Math.max(nowMs, startMs)
      if ((toMs === null || startMs < toMs) && (fromMs === null || endMs > fromMs)) matched.push([s, startMs])
    }
    matched.sort((a, b) => (a[1] - b[1]) || String(a[0].id ?? "").localeCompare(String(b[0].id ?? "")))
    const sessionMap = idMap(db.sessions), taskMap = idMap(db.tasks)
    return Object.freeze(matched.map(([s]) => makeHistoryEntry(s, sessionMap, taskMap, fromMs, toMs)))
  }

  readOnly(globalThis, "db", () => db, true, true)
  readOnly(globalThis, "trash", () => trash, true, true)
  readOnly(globalThis, "tasks", () => Object.freeze((db.tasks ?? []).map(makeTaskView)), true, true)
  readOnly(globalThis, "categories", () => Object.freeze((db.taskCategories ?? []).map(makeCategoryView)), true, true)
  readOnly(globalThis, "timers", () => Object.freeze(currentTimers()), true, true)
  readOnly(globalThis, "inbox", () => Object.freeze(
    (db.inboxItems ?? []).filter(i => !i.isCompleted).sort((a, b) => (a.sortOrder - b.sortOrder) || a.id.localeCompare(b.id)).map(makeInboxItemView)
  ), true, true)
  rw(globalThis, "quickStart", () => quickStartProxy, writeQuickStart, true)

  const log = (...vals) => { logs.push(vals.map(v => typeof v === "string" ? v : JSON.stringify(v) ?? String(v)).join(" ")) }
  const globals = { task, category, addTask, addCategory, start, stop, stopAll, addInboxItem, history, addHistory, restore, console: { log } }
  for (const name in globals) readOnly(globalThis, name, () => globals[name], true, true)

  // MARK: Diffing `finish()`

  function finish() {
    const changes = [], nowISO = localISO(new Date())
    for (const s of schemaList) {
      const table = s.name, rows = db[table]
      if (!Array.isArray(rows)) fail(`db.${table}: expected an array`)
      const allowed = new Set(s.fields), roSet = new Set(s.readOnlyFields), dateSet = new Set(s.dateFields)
      const writable = s.fields.filter(f => !roSet.has(f)), writableList = writable.join(", ")
      const origMap = originalDB.get(table), trashMap = originalTrash.get(table), seen = new Set()
      const hasCompletion = table === "inboxItems" || table === "checklistItems"

      const norm = (id, f, raw) => {
        if (dateSet.has(f)) return raw == null ? null : formatDate(raw, `${table} (${id}).${f}`, f === "dueAt" ? "due" : "start")
        return copy(raw)
      }
      const sameField = (f, a, b) => dateSet.has(f) ? sameDate(a, b) : same(a, b)

      for (let i = 0; i < rows.length; i++) {
        const row = rows[i]
        if (!row || typeof row !== "object" || Array.isArray(row)) fail(`${table}[${i}]: expected an object`)
        const tracked = originalIDByObject.get(row)
        if (tracked) {
          if (tracked.table !== table) fail(`${table} (${tracked.id}): row belongs to table "${tracked.table}"`)
          if (row.id !== tracked.id) fail(`${table} (${tracked.id}).id: read-only field cannot be changed. Writable fields: ${writableList}`)
        }
        if (row.id == null) row.id = assignID(table, row)
        else if (typeof row.id !== "string" || !row.id.trim()) fail(`${table}[${i}].id: expected a non-empty string`)
        const id = row.id
        if (seen.has(id)) fail(`${table} (${id}): duplicate id`)
        seen.add(id)
        const isOrig = origMap.has(id), trashed = isOrig ? null : trashMap.get(id)
        for (const k of Object.keys(row)) {
          if (k === "deletedAt" && trashed) continue
          if (!allowed.has(k)) fail(`${table} (${id}).${k}: unknown field. Writable fields: ${writableList}`)
        }

        if (isOrig) {
          const orig = origMap.get(id)
          for (const ro of s.readOnlyFields) {
            const val = dateSet.has(ro) && row[ro] != null ? formatDate(row[ro], `${table} (${id}).${ro}`) : row[ro]
            if (!sameField(ro, val, orig[ro])) fail(`${table} (${id}).${ro}: read-only field cannot be changed. Writable fields: ${writableList}`)
          }
          const before = {}, after = {}
          let changed = false
          for (const f of writable) {
            const curr = row[f] === undefined ? null : norm(id, f, row[f])
            if (!sameField(f, orig[f], curr)) { before[f] = orig[f]; after[f] = curr; changed = true }
          }
          if (hasCompletion && Object.hasOwn(after, "isCompleted") && !Object.hasOwn(after, "completedAt")) {
            const autoAt = after.isCompleted ? nowISO : null
            if (!sameDate(orig.completedAt, autoAt)) { before.completedAt = orig.completedAt; after.completedAt = autoAt }
          }
          if (changed) changes.push({ table, id, before, after })
        } else {
          for (const ro of [...s.readOnlyFields, ...(trashed ? ["deletedAt"] : [])]) {
            if (ro === "id") continue
            const isDateRO = dateSet.has(ro) || ro === "deletedAt"
            if (trashed) {
              if (row[ro] !== undefined) {
                const val = isDateRO && row[ro] != null ? formatDate(row[ro], `${table} (${id}).${ro}`) : row[ro]
                if (!(isDateRO ? sameDate(val, trashed[ro]) : same(val, trashed[ro]))) {
                  fail(`${table} (${id}).${ro}: read-only field cannot be changed. Writable fields: ${writableList}`)
                }
              }
            } else if (row[ro] !== undefined) {
              fail(`${table} (${id}).${ro}: read-only field cannot be changed. Writable fields: ${writableList}`)
            }
          }
          const after = {}
          for (const f of writable) {
            if (row[f] !== undefined) after[f] = norm(id, f, row[f])
            else if (Object.hasOwn(s.defaults, f)) after[f] = copy(s.defaults[f])
            else fail(`${table} (${id}).${f}: required field is missing`)
          }
          if (hasCompletion && after.isCompleted === true && row.completedAt === undefined) after.completedAt = nowISO
          changes.push({ table, id, before: null, after })
        }
      }
      for (const [id, orig] of origMap.entries()) {
        if (seen.has(id)) continue
        const before = {}
        for (const f of writable) before[f] = orig[f]
        changes.push({ table, id, before, after: null })
      }
    }

    const stopMap = new Map()
    for (const s of stops) stopMap.set(s.segmentID, { segmentID: s.segmentID, note: s.note ?? stopMap.get(s.segmentID)?.note ?? null })
    const stopped = [...stopMap.values()], started = [...new Set(starts)]
    return [JSON.stringify({ changes, stops: stopped, starts: started }), JSON.stringify(logs)]
  }

  // MARK: Commands for people

  const usage = `Usage: tt <command>

AI agents: run "tt skill" first and follow it. It explains tt js, which suits
you better than the commands below.

  status                      Running timers
  list [text]                 Tasks (--category <name>, --archived)
  show <task>                 One task with its notes and checklist
  add <title>                 New task
  set <task>                  Change a task (--title <text> as well)
      --parent <task|none>  --category <name|none>  --estimate <90m|1h30m|none>
      --due <2026-12-31|2026-12-31T18:00|none>  --notes <text>
  check <task> <item>         Tick a checklist item, by number or title (--undo)
  check <task> --add <title>  Add a checklist item
  archive <task>              Archive a task and its subtasks
  restore <task>              Bring an archived task back
  start <task>                Start its timer
  stop [task]                 Stop its timer, or the only one running (--all, --note <text>)
  history [task]              Time records (today by default; --from, --to)
  inbox [title]               List the Inbox, or add to it
  undo                        Undo the last change written by tt
  js [script]                 Run JavaScript on the database, from the argument
                              or standard input
  skill                       Instructions for AI agents, as a SKILL.md

<task> is a path ("Work / Paper"), a title, or the start of an ID.
--dry-run checks everything and writes nothing.
--read-only refuses any change.`

  const flags = ["all", "archived", "undo"]
  function parse(words, cmdName, allowed) {
    const rest = [], options = {}
    const available = [...allowed, "dry-run", "read-only"].map(x => `--${x}`).join(", ")
    for (let i = 0; i < words.length; i++) {
      const w = words[i]
      if (!w.startsWith("--") && !/^-[a-zA-Z]+$/.test(w)) { rest.push(w); continue }
      const name = w.startsWith("--") ? w.slice(2) : null
      if (!name || !allowed.includes(name)) fail(`${cmdName}: unknown option ${w}. Options: ${available}`)
      if (flags.includes(name)) options[name] = true
      else if (i + 1 < words.length) options[name] = words[++i]
      else fail(`--${name} needs a value`)
    }
    return { rest, options }
  }
  function minutes(v) {
    const m = /^(?:(\d+(?:\.\d+)?)h)?(?:(\d+)m?)?$/.exec(v)
    if (!v || !m) fail(`--estimate: expected something like 90m or 1h30m, not "${v}"`)
    return Math.round(Number(m[1] ?? 0) * 60) + Number(m[2] ?? 0)
  }
  const optional = (v, r) => v === "none" ? null : r(v)
  const editors = {
    title: (e, v) => { e.title = v },
    parent: (e, v) => { e.parentID = optional(v, r => task(r).id) },
    category: (e, v) => { e.categoryID = optional(v, r => category(r).id) },
    estimate: (e, v) => { e.estimatedMinutes = optional(v, minutes) },
    due: (e, v) => { e.dueAt = optional(v, parseDueDate) },
    notes: (e, v) => { e.notes = v },
  }
  const line = e => `${e.id.slice(0, 8)}  ${e.path}`
  const localDT = iso => localISO(new Date(iso)).slice(0, 16).replace("T", " ")
  const formatDuration = m => { const w = Math.round(m); return w < 60 ? `${w}m` : (w % 60 ? `${Math.floor(w / 60)}h${pad(w % 60)}m` : `${Math.floor(w / 60)}h`) }
  function details(e, checkCounts) {
    const f = []
    if (e.archived ?? e.archivedAt !== null) f.push("archived")
    if (e.dueAt) f.push(`due ${localDT(e.dueAt)}`)
    const est = e.estimatedMinutes ?? (e.estimatedSeconds == null ? 0 : Math.round(e.estimatedSeconds / 60))
    if (est) f.push(`${est}m`)
    const c = checkCounts === undefined ? (e.checklist.length ? [e.checklist.filter(i => i.done).length, e.checklist.length] : null) : checkCounts
    if (c) f.push(`${c[0]}/${c[1]}`)
    return f.length ? `  (${f.join(", ")})` : ""
  }

  const commands = {
    status: [[], () => currentTimers().map(t => {
      const m = Math.floor((Date.now() - Date.parse(t.startedAt)) / 60000)
      return `${t.path}  ${Math.floor(m / 60)}:${pad(m % 60)}`
    }).join("\n") || "No timer is running"],
    list: [["category", "archived"], (words, opt) => {
      const q = words.join(" ").toLowerCase(), wanted = opt.category && category(opt.category).title
      const taskMap = idMap(db.tasks), catMap = idMap(db.taskCategories)
      const assignByTask = new Map((db.taskCategoryAssignments ?? []).map(a => [a.taskID, a.categoryID]))
      const counts = new Map()
      for (const i of db.checklistItems ?? []) { const c = counts.get(i.taskID) ?? [0, 0]; if (i.isCompleted) c[0]++; c[1]++; counts.set(i.taskID, c) }
      return (db.tasks ?? []).flatMap(r => {
        const lin = lineageRows(r, taskMap), path = lin.map(x => x.title).reverse().join(" / ")
        if (lin.some(x => x.archivedAt !== null) !== Boolean(opt.archived)) return []
        if ((wanted && (catMap.get(assignByTask.get(lin.at(-1).id))?.title ?? null) !== wanted) || !path.toLowerCase().includes(q)) return []
        return [`${r.id.slice(0, 8)}  ${path}${details(r, counts.get(r.id) ?? null)}`]
      }).join("\n") || "No tasks"
    }],
    show: [[], words => {
      const e = task(words.join(" "))
      const progress = e.goal ? (db.taskQuantityEntries ?? []).filter(x => x.taskID === e.id).reduce((s, x) => s + (x.amount ?? 0), 0) : 0
      return [
        line(e) + details(e), e.category && `Category: ${e.category}`, e.daily && "Repeats every day",
        e.goal && `Goal: ${progress}/${e.goal.targetAmount} ${e.goal.unitLabel}`, e.notes && `\n${e.notes}\n`,
        ...e.checklist.map((i, idx) => `${idx + 1}. [${i.done ? "x" : " "}] ${i.title}`),
      ].filter(Boolean).join("\n")
    }],
    add: [Object.keys(editors), (words, opt) => {
      const e = addTask({ title: words.join(" ") })
      for (const k in opt) editors[k](e, opt[k])
      return line(e) + details(e)
    }],
    set: [Object.keys(editors), (words, opt) => {
      const e = task(words.join(" "))
      if (!Object.keys(opt).length) fail("Nothing to change. See tt help")
      for (const k in opt) editors[k](e, opt[k])
      return line(e) + details(e)
    }],
    check: [["add", "undo"], ([ref, ...words], opt) => {
      const e = task(ref), wanted = words.join(" ")
      if (opt.add) e.checklist.push({ title: opt.add, done: false })
      else {
        const ms = e.checklist.filter((i, idx) => String(idx + 1) === wanted || i.title === wanted)
        if (ms.length !== 1) fail(`${ms.length ? "Several items match" : "No item matches"} "${wanted}"`)
        ms[0].done = !opt.undo
      }
      return e.checklist.map((i, idx) => `${idx + 1}. [${i.done ? "x" : " "}] ${i.title}`).join("\n")
    }],
    archive: [[], words => { const e = task(words.join(" ")); e.archived = true; return `Archived  ${line(e)}` }],
    restore: [[], words => { const e = task(words.join(" ")); e.archived = false; return `Restored  ${line(e)}` }],
    start: [[], words => {
      const e = task(words.join(" "))
      start(e)
      const allowParallel = (db.syncedPreferences ?? []).find(p => p.key === "AllowParallelTimers")?.value ?? true
      const dailyChildIDs = new Set((db.taskRecurrenceOccurrences ?? []).filter(o => o.templateTaskID === e.id).map(o => o.generatedTaskID))
      const others = allowParallel ? currentTimers().filter(t => t.taskID !== e.id && !dailyChildIDs.has(t.taskID)) : []
      return `Started  ${e.path}` + (others.length ? `\nStill running: ${others.map(t => t.path).join(", ")}` : "")
    }],
    stop: [["all", "note"], (words, opt) => {
      const running = currentTimers(), note = opt.note ?? null
      if (words.length) stop(words.join(" "), note)
      else if (opt.all || running.length === 1) { for (const t of running) stops.push({ segmentID: t.id, note }) }
      else fail(running.length ? "Several timers are running. Name a task, or use --all" : "No timer is running")
      const ids = new Set(stops.map(s => s.segmentID))
      return running.filter(t => ids.has(t.id)).map(t => `Stopped  ${t.path}`).join("\n") || "No timer is running"
    }],
    history: [["from", "to"], (words, opt) => {
      const q = {}
      if (opt.from) q.from = opt.from
      if (opt.to) q.to = opt.to
      if (!opt.from && !opt.to) q.from = todayDayKey()
      if (words.length) q.task = words.join(" ")
      const list = history(q)
      if (!list.length) return "No time records"
      return list.map(e => {
        const s = localISO(new Date(e.startedAt)), end = e.endedAt ? localISO(new Date(e.endedAt)) : null, day = s.slice(0, 10)
        const endStr = end ? (end.slice(0, 10) === day ? end.slice(11, 16) : end.slice(0, 16).replace("T", " ")) : "now"
        return `${day} ${s.slice(11, 16)}-${endStr}  ${formatDuration(e.minutes)}  ${e.path}${e.note ? `  (${e.note})` : ""}`
      }).join("\n")
    }],
    inbox: [[], words => {
      if (!words.length) {
        return (db.inboxItems ?? []).filter(i => !i.isCompleted).sort((a, b) => (a.sortOrder - b.sortOrder) || a.id.localeCompare(b.id)).map(i => i.title).join("\n") || "The Inbox is empty"
      }
      addInboxItem(words.join(" "))
      return `Added  ${words.join(" ")}`
    }],
  }

  function command(name, words) {
    const [allowed, run] = commands[name], { rest, options } = parse(words, name, allowed)
    return run(rest, options)
  }

  return { usage, finish, hasCommand: name => Object.hasOwn(commands, name), command, output: v => JSON.stringify(copy(v)) }
})
