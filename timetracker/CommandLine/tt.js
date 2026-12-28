// What `tt` runs scripts and commands in. The app sends a projection of every
// business table (`db` + `trash`), scripts mutate `db` directly or through
// views, and `finish()` diffs initial vs final rows into `{table, id, before, after}`.
(function (json, uuid, deterministicID) {
  "use strict"

  const state = JSON.parse(json)
  const fail = msg => { throw new Error(msg) }
  const copy = v => v === undefined ? null : JSON.parse(JSON.stringify(v))
  const same = (a, b) => JSON.stringify(a) === JSON.stringify(b)
  const readOnly = (obj, name, get, enumerable = true) => Object.defineProperty(obj, name, { get, enumerable })
  const rw = (obj, name, get, set) => Object.defineProperty(obj, name, { get, set, enumerable: true })
  const text = (v, f) => typeof v === "string" ? v : fail(`${f}: expected text`)
  const flag = (v, f) => typeof v === "boolean" ? v : fail(`${f}: expected true or false`)
  const checkFields = (obj, allowed, what) => {
    if (!obj || typeof obj !== "object" || Array.isArray(obj)) fail(`${what}: expected an object`)
    for (const k of Object.keys(obj)) if (!allowed.includes(k)) fail(`${what}: unknown field "${k}". Fields: ${allowed.join(", ")}`)
  }

  // MARK: Dates

  const pad = n => String(n).padStart(2, "0")
  function localISO(date) {
    const off = -date.getTimezoneOffset(), size = Math.abs(off)
    const local = new Date(date.getTime() + off * 60000).toISOString().slice(0, 19)
    return `${local}${off < 0 ? "-" : "+"}${pad(Math.floor(size / 60))}:${pad(size % 60)}`
  }
  const todayDayKey = () => { const d = new Date(); return `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}` }
  const parseDate = (v, f, daySuffix) => {
    if (v == null) return null
    const isDay = typeof v === "string" && /^\d{4}-\d\d-\d\d$/.test(v)
    const d = v instanceof Date ? v : new Date(isDay ? `${v}${daySuffix}` : v)
    if (isNaN(d)) fail(`${f}: not a date: ${v}`)
    return d
  }
  const parseDueDate = v => parseDate(v, "dueAt", "T23:59:00")?.toISOString() ?? null
  const parseTimestampISO = (v, f) => parseDate(v, f, "T00:00:00").toISOString()

  // MARK: Raw database tables (`db` and `trash`)

  const schemaList = state?.schema ?? []
  const originalDB = new Map(), originalTrash = new Map(), originalIDByObject = new WeakMap()
  const db = {}, trash = {}

  for (const s of schemaList) {
    const active = state.db[s.name] ?? [], trashed = state.trash[s.name] ?? []
    const oA = new Map(), oT = new Map()
    for (const r of active) { oA.set(r.id, copy(r)); originalIDByObject.set(r, { table: s.name, id: r.id }) }
    for (const r of trashed) { oT.set(r.id, copy(r)); originalIDByObject.set(r, { table: s.name, id: r.id }) }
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
  const nextSortOrder = rows => rows.reduce((m, r) => (typeof r.sortOrder === "number" && r.sortOrder > m ? r.sortOrder : m), 0) + SORT_STEP
  const taskRowByID = id => db.tasks?.find(r => r.id === id)
  const categoryRowByID = id => db.taskCategories?.find(r => r.id === id)
  const sessionRowByID = id => db.sessions?.find(r => r.id === id)

  function lineageRows(row) {
    const line = [], seen = new Set()
    for (let cur = row; cur && !seen.has(cur.id); cur = cur.parentID ? taskRowByID(cur.parentID) : undefined) {
      seen.add(cur.id); line.push(cur)
    }
    return line
  }
  const pathOfRow = row => lineageRows(row).map(r => r.title).reverse().join(" / ")

  function subtreeTaskIDs(rootID) {
    const ids = new Set([rootID])
    for (let grew = true; grew;) {
      grew = false
      for (const r of db.tasks ?? []) if (!ids.has(r.id) && r.parentID && ids.has(r.parentID)) { ids.add(r.id); grew = true }
    }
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
    return Object.seal(v)
  }

  function makeChecklistItemView(row) {
    const v = {}
    readOnly(v, "id", () => row.id)
    rw(v, "title", () => row.title, s => { row.title = text(s, "checklist item title") })
    rw(v, "done", () => Boolean(row.isCompleted), b => {
      const next = flag(b, "done")
      if (Boolean(row.isCompleted) !== next) { row.isCompleted = next; row.completedAt = next ? new Date().toISOString() : null }
    })
    return Object.seal(v)
  }

  const sortedChecklistRows = taskID => (db.checklistItems ?? [])
    .filter(r => r.taskID === taskID)
    .sort((a, b) => (a.sortOrder - b.sortOrder) || String(a.id).localeCompare(String(b.id)))

  function replaceTaskChecklist(taskID, items) {
    if (!Array.isArray(items)) fail("checklist: expected an array")
    const prev = sortedChecklistRows(taskID), prevIDs = prev.map(r => r.id)
    let order = nextSortOrder(prev)
    const resolved = items.map(item => {
      if (typeof item === "string") { const r = { id: uuid(), taskID, title: item, isCompleted: false, sortOrder: order, completedAt: null }; order += SORT_STEP; return r }
      if (!item || typeof item !== "object" || Array.isArray(item)) fail("checklist item: expected an object or string")
      if (typeof item.id === "string") {
        const existing = db.checklistItems.find(r => r.id === item.id && r.taskID === taskID)
        if (existing) return existing
      }
      checkFields(item, ["id", "title", "done"], "checklist item")
      const done = flag(item.done ?? false, "done")
      const r = { id: typeof item.id === "string" ? item.id : uuid(), taskID, title: text(item.title, "checklist item title"), isCompleted: done, sortOrder: order, completedAt: done ? new Date().toISOString() : null }
      order += SORT_STEP
      return r
    })
    const keptPrev = prevIDs.filter(id => resolved.some(r => r.id === id))
    const keptNext = resolved.filter(r => prevIDs.includes(r.id)).map(r => r.id)
    const reordered = keptPrev.length !== keptNext.length || keptPrev.some((id, i) => id !== keptNext[i])
      || resolved.some((r, i) => i > 0 && r.sortOrder <= resolved[i - 1].sortOrder)
    if (reordered) resolved.forEach((r, i) => { r.sortOrder = (i + 1) * SORT_STEP })
    db.checklistItems = db.checklistItems.filter(r => r.taskID !== taskID).concat(resolved)
  }

  function makeTaskView(row) {
    const v = {}
    readOnly(v, "id", () => row.id)
    readOnly(v, "path", () => pathOfRow(row))
    readOnly(v, "category", () => {
      const root = lineageRows(row).at(-1)
      const a = (db.taskCategoryAssignments ?? []).find(x => x.taskID === root.id)
      return a ? (categoryRowByID(a.categoryID)?.title ?? null) : null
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
    rw(v, "done", () => row.completedAt !== null, val => {
      if (flag(val, "done")) { if (row.completedAt === null) row.completedAt = new Date().toISOString() }
      else row.completedAt = null
    })
    rw(v, "archived", () => row.archivedAt !== null, val => {
      if (flag(val, "archived")) { if (row.archivedAt === null) row.archivedAt = new Date().toISOString() }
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
    return Object.seal(v)
  }

  function makeNamedView(row, fieldLabel) {
    const v = {}
    readOnly(v, "id", () => row.id)
    rw(v, "title", () => row.title, s => { row.title = text(s, fieldLabel) })
    return Object.seal(v)
  }

  function makeHistoryEntry(seg) {
    const v = {}
    readOnly(v, "id", () => seg.id)
    readOnly(v, "sessionID", () => seg.sessionID)
    rw(v, "taskID", () => seg.taskID, val => {
      const next = text(val, "taskID")
      if (next === seg.taskID) return
      const session = sessionRowByID(seg.sessionID)
      const siblings = (db.segments ?? []).filter(s => s.sessionID === seg.sessionID && s.id !== seg.id)
      const title = taskRowByID(next)?.title ?? null
      if (siblings.length) {
        const sid = uuid()
        db.sessions.push({ id: sid, taskID: next, titleSnapshot: title, source: seg.source, startedAt: seg.startedAt, endedAt: seg.endedAt, note: session?.note ?? null })
        seg.sessionID = sid; seg.taskID = next
      } else {
        seg.taskID = next
        if (session) { session.taskID = next; if (title !== null) session.titleSnapshot = title }
      }
    })
    readOnly(v, "path", () => { const t = taskRowByID(seg.taskID); return t ? pathOfRow(t) : (sessionRowByID(seg.sessionID)?.titleSnapshot ?? "") })
    rw(v, "startedAt", () => seg.startedAt, val => { seg.startedAt = parseTimestampISO(val, "startedAt") })
    rw(v, "endedAt", () => seg.endedAt, val => { seg.endedAt = val == null ? null : parseTimestampISO(val, "endedAt") })
    readOnly(v, "minutes", () => Math.round(Math.max(0, (seg.endedAt ? Date.parse(seg.endedAt) : Date.now()) - Date.parse(seg.startedAt)) / 6000) / 10)
    readOnly(v, "source", () => seg.source)
    rw(v, "note", () => sessionRowByID(seg.sessionID)?.note ?? null, val => {
      const session = sessionRowByID(seg.sessionID)
      if (!session) fail(`history entry ${seg.id}: owning session ${seg.sessionID} not found`)
      session.note = (val == null || val === "") ? null : text(val, "note")
    })
    return Object.seal(v)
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
  const currentTimers = () => (db.segments ?? [])
    .filter(s => s.endedAt === null && sessionRowByID(s.sessionID) && taskRowByID(s.taskID))
    .sort((a, b) => (Date.parse(a.startedAt) - Date.parse(b.startedAt)) || a.id.localeCompare(b.id))
    .map(s => Object.freeze({ id: s.id, taskID: s.taskID, path: pathOfRow(taskRowByID(s.taskID)), startedAt: s.startedAt }))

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

  const task = ref => find(ref, (db.tasks ?? []).map(makeTaskView), "tasks", e => e.path)
  const category = ref => find(ref, (db.taskCategories ?? []).map(r => makeNamedView(r, "category title")), "categories", e => e.title)

  const lineRowByView = new WeakMap()
  const normalizeDayKey = raw => {
    if (raw == null) return todayDayKey()
    if (raw instanceof Date) {
      if (isNaN(raw)) fail("day: invalid Date")
      return `${raw.getFullYear()}-${pad(raw.getMonth() + 1)}-${pad(raw.getDate())}`
    }
    const key = text(raw, "dayKey").trim()
    if (!/^\d{4}-\d\d-\d\d$/.test(key)) fail(`day: expected "YYYY-MM-DD", not "${raw}"`)
    return key
  }
  const sortedPageLineRows = dayKey => (db.pageLines ?? [])
    .filter(r => r.dayKey === dayKey)
    .sort((a, b) => (a.sortOrder - b.sortOrder) || String(a.id).localeCompare(String(b.id)))

  function makePageLineView(row) {
    const v = {}
    readOnly(v, "id", () => row.id)
    readOnly(v, "dayKey", () => row.dayKey)
    rw(v, "kind", () => row.kind, val => {
      const k = text(val, "kind")
      if (!["text", "heading", "task"].includes(k)) fail(`kind: expected text, heading or task, not "${k}"`)
      row.kind = k
    })
    rw(v, "text", () => row.text ?? "", val => { row.text = val == null ? "" : text(val, "text") })
    rw(v, "taskID", () => row.taskID, val => {
      const next = val ?? null
      if (next !== null && typeof next !== "string") fail("taskID: expected an ID or null")
      row.taskID = next
    })
    rw(v, "task",
      () => row.taskID ? (taskRowByID(row.taskID) ? pathOfRow(taskRowByID(row.taskID)) : row.taskID) : null,
      val => {
        if (val == null) { row.taskID = null; return }
        row.taskID = task(val).id
        row.kind = "task"
      }
    )
    rw(v, "minutes", () => row.minutes, val => {
      if (val == null) { row.minutes = null; return }
      if (!Number.isInteger(val) || val <= 0) fail("minutes: expected a positive whole number or null")
      row.minutes = val
    })
    rw(v, "reason", () => row.reason, val => { row.reason = (val == null || val === "") ? null : text(val, "reason") })
    rw(v, "done", () => row.completedAt !== null, val => {
      if (flag(val, "done")) { if (row.completedAt === null) row.completedAt = new Date().toISOString() }
      else row.completedAt = null
    })
    lineRowByView.set(v, row)
    return Object.seal(v)
  }

  function replaceDayLines(dayKey, items) {
    if (!Array.isArray(items)) fail("day lines: expected an array")
    const prev = sortedPageLineRows(dayKey), prevIDs = prev.map(r => r.id)
    let order = nextSortOrder(prev)
    const resolved = items.map(item => {
      if (typeof item === "string") {
        const r = { id: uuid(), dayKey, kind: "text", text: item, taskID: null, minutes: null, reason: null, completedAt: null, sortOrder: order }
        order += SORT_STEP; return r
      }
      if (!item || typeof item !== "object" || Array.isArray(item)) fail("day line: expected an object or string")
      const existingFromView = lineRowByView.get(item)
      if (existingFromView) { existingFromView.dayKey = dayKey; return existingFromView }
      if (typeof item.id === "string") {
        const existing = (db.pageLines ?? []).find(r => r.id === item.id && r.dayKey === dayKey)
        if (existing) return existing
      }
      checkFields(item, ["id", "kind", "text", "task", "taskID", "minutes", "reason", "done"], "day line")
      const resolvedTaskID = item.task != null ? task(item.task).id : (item.taskID ?? null)
      if (resolvedTaskID !== null && typeof resolvedTaskID !== "string") fail("taskID: expected an ID or null")
      const kind = item.kind != null ? text(item.kind, "kind") : (resolvedTaskID != null ? "task" : "text")
      if (!["text", "heading", "task"].includes(kind)) fail(`kind: expected text, heading or task, not "${kind}"`)
      const done = flag(item.done ?? false, "done")
      const minutes = item.minutes == null ? null : (Number.isInteger(item.minutes) && item.minutes > 0 ? item.minutes : fail("minutes: expected a positive whole number or null"))
      const reason = (item.reason == null || item.reason === "") ? null : text(item.reason, "reason")
      const r = {
        id: typeof item.id === "string" ? item.id : uuid(),
        dayKey,
        kind,
        text: item.text == null ? "" : text(item.text, "text"),
        taskID: resolvedTaskID,
        minutes,
        reason,
        completedAt: done ? new Date().toISOString() : null,
        sortOrder: order,
      }
      order += SORT_STEP
      return r
    })
    const keptPrev = prevIDs.filter(id => resolved.some(r => r.id === id))
    const keptNext = resolved.filter(r => prevIDs.includes(r.id)).map(r => r.id)
    const reordered = keptPrev.length !== keptNext.length || keptPrev.some((id, i) => id !== keptNext[i])
      || resolved.some((r, i) => i > 0 && r.sortOrder <= resolved[i - 1].sortOrder)
    if (reordered) resolved.forEach((r, i) => { r.sortOrder = (i + 1) * SORT_STEP })
    const movedIDs = new Set(resolved.map(r => r.id))
    db.pageLines = (db.pageLines ?? []).filter(r => r.dayKey !== dayKey && !movedIDs.has(r.id)).concat(resolved)
  }

  const day = raw => {
    const key = normalizeDayKey(raw)
    return makeLiveListProxy(() => sortedPageLineRows(key).map(makePageLineView), items => replaceDayLines(key, items))
  }

  function addTask(values) {
    const order = ["title", "parentID", "categoryID", "notes", "estimatedMinutes", "dueAt", "goal", "daily", "checklist", "done", "archived"]
    checkFields(values, order, "addTask")
    const siblings = (db.tasks ?? []).filter(r => r.parentID === (values.parentID ?? null))
    const row = { id: uuid(), title: "", parentID: null, sortOrder: nextSortOrder(siblings), colorHex: null, iconName: null, estimatedSeconds: null, dueAt: null, notes: null, completedAt: null, archivedAt: null }
    db.tasks.push(row)
    const view = makeTaskView(row)
    for (const k of order) if (Object.hasOwn(values, k) && values[k] !== undefined) view[k] = values[k]
    return view
  }
  function addCategory(values) {
    checkFields(values, ["title"], "addCategory")
    const row = { id: uuid(), title: text(values.title, "category title"), colorHex: null, iconName: null, includesInForecast: true, sortOrder: nextSortOrder(db.taskCategories ?? []) }
    db.taskCategories.push(row)
    return makeNamedView(row, "category title")
  }
  function addInboxItem(title) {
    const row = { id: uuid(), title: text(title, "inbox item"), notes: null, isCompleted: false, sortOrder: nextSortOrder((db.inboxItems ?? []).filter(i => !i.isCompleted)), completedAt: null }
    db.inboxItems.push(row)
    return makeNamedView(row, "inbox item")
  }
  const start = ref => { starts.push(task(ref).id) }
  function stop(ref, note) {
    const { id, path } = task(ref)
    const running = currentTimers().filter(t => t.taskID === id)
    if (!running.length) fail(`No timer is running for "${path}"`)
    const stopNote = note == null ? null : text(note, "note")
    for (const t of running) stops.push({ segmentID: t.id, note: stopNote })
  }
  const stopAll = () => { for (const t of currentTimers()) stops.push({ segmentID: t.id, note: null }) }

  function history(options = {}) {
    checkFields(options, ["from", "to", "task"], "history")
    const fromMs = options.from != null ? parseDate(options.from, "from", "T00:00:00").getTime() : null
    const toMs = options.to != null ? parseDate(options.to, "to", "T00:00:00").getTime() : null
    if (fromMs !== null && toMs !== null && toMs <= fromMs) return []
    const allowed = options.task != null ? subtreeTaskIDs(task(options.task).id) : null
    const nowMs = Date.now()
    return (db.segments ?? [])
      .filter(s => {
        if (allowed && !allowed.has(s.taskID)) return false
        const startMs = Date.parse(s.startedAt), endMs = s.endedAt ? Date.parse(s.endedAt) : Math.max(nowMs, startMs)
        return (toMs === null || startMs < toMs) && (fromMs === null || endMs > fromMs)
      })
      .sort((a, b) => (Date.parse(a.startedAt) - Date.parse(b.startedAt)) || a.id.localeCompare(b.id))
      .map(makeHistoryEntry)
  }

  readOnly(globalThis, "db", () => db)
  readOnly(globalThis, "trash", () => trash)
  readOnly(globalThis, "tasks", () => Object.freeze((db.tasks ?? []).map(makeTaskView)))
  readOnly(globalThis, "categories", () => Object.freeze((db.taskCategories ?? []).map(r => makeNamedView(r, "category title"))))
  readOnly(globalThis, "timers", () => Object.freeze(currentTimers()))
  readOnly(globalThis, "inbox", () => Object.freeze(
    (db.inboxItems ?? []).filter(i => !i.isCompleted).sort((a, b) => (a.sortOrder - b.sortOrder) || a.id.localeCompare(b.id)).map(r => makeNamedView(r, "inbox item"))
  ))
  rw(globalThis, "quickStart", () => quickStartProxy, writeQuickStart)

  const log = (...vals) => { logs.push(vals.map(v => typeof v === "string" ? v : JSON.stringify(v) ?? String(v)).join(" ")) }
  const globals = { task, category, addTask, addCategory, start, stop, stopAll, addInboxItem, history, day, console: { log } }
  for (const name in globals) readOnly(globalThis, name, () => globals[name])

  // MARK: Diffing `finish()`

  function finish() {
    const changes = []
    for (const s of schemaList) {
      const table = s.name, rows = db[table]
      if (!Array.isArray(rows)) fail(`db.${table}: expected an array`)
      const allowed = new Set(s.fields), roSet = new Set(s.readOnlyFields), dateSet = new Set(s.dateFields)
      const writable = s.fields.filter(f => !roSet.has(f))
      const origMap = originalDB.get(table), trashMap = originalTrash.get(table), seen = new Set()

      const norm = (id, f, raw) => {
        if (dateSet.has(f) && raw instanceof Date) {
          if (isNaN(raw)) fail(`${table} (${id}).${f}: invalid Date`)
          return raw.toISOString()
        }
        return copy(raw)
      }

      for (let i = 0; i < rows.length; i++) {
        const row = rows[i]
        if (!row || typeof row !== "object" || Array.isArray(row)) fail(`${table}[${i}]: expected an object`)
        const tracked = originalIDByObject.get(row)
        if (tracked) {
          if (tracked.table !== table) fail(`${table} (${tracked.id}): row belongs to table "${tracked.table}"`)
          if (row.id !== tracked.id) fail(`${table} (${tracked.id}).id: read-only field cannot be changed`)
        }
        if (row.id == null) row.id = assignID(table, row)
        else if (typeof row.id !== "string" || !row.id.trim()) fail(`${table}[${i}].id: expected a non-empty string`)
        const id = row.id
        if (seen.has(id)) fail(`${table} (${id}): duplicate id`)
        seen.add(id)
        for (const k of Object.keys(row)) if (!allowed.has(k)) fail(`${table} (${id}).${k}: unknown field. Fields: ${s.fields.join(", ")}`)

        if (origMap.has(id)) {
          const orig = origMap.get(id)
          for (const ro of s.readOnlyFields) if (!same(row[ro], orig[ro])) fail(`${table} (${id}).${ro}: read-only field cannot be changed`)
          const before = {}, after = {}
          let changed = false
          for (const f of writable) {
            const curr = row[f] === undefined ? null : norm(id, f, row[f])
            if (!same(orig[f], curr)) { before[f] = orig[f]; after[f] = curr; changed = true }
          }
          if (changed) changes.push({ table, id, before, after })
        } else {
          const trashed = trashMap.get(id)
          for (const ro of s.readOnlyFields) {
            if (ro === "id") continue
            if (trashed ? (row[ro] !== undefined && !same(row[ro], trashed[ro])) : row[ro] !== undefined) {
              fail(`${table} (${id}).${ro}: read-only field cannot be changed`)
            }
          }
          const after = {}
          for (const f of writable) {
            if (row[f] !== undefined) after[f] = norm(id, f, row[f])
            else if (Object.hasOwn(s.defaults, f)) after[f] = copy(s.defaults[f])
            else fail(`${table} (${id}).${f}: required field is missing`)
          }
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
    const timersByID = new Map(currentTimers().map(t => [t.id, t]))

    const summary = [
      ...changes,
      ...stopped.map(s => ({ action: "stop", segmentID: s.segmentID, name: timersByID.get(s.segmentID)?.path ?? s.segmentID, ...(s.note !== null ? { note: s.note } : {}) })),
      ...started.map(id => ({ action: "start", taskID: id, name: taskRowByID(id) ? pathOfRow(taskRowByID(id)) : id })),
    ]
    const lines = [
      ...changes.map(c => {
        const sid = c.id.slice(0, 8)
        if (c.before === null) {
          const fs = Object.entries(c.after).filter(([, v]) => v !== null && v !== "" && v !== false).map(([k, v]) => `  ${k}: ${JSON.stringify(v)}`)
          return [`+ ${c.table}  ${sid}`, ...fs].join("\n")
        }
        if (c.after === null) return `- ${c.table}  ${sid}${c.before.title ? `  ${c.before.title}` : ""}`
        return [`~ ${c.table}  ${sid}`, ...Object.keys(c.after).map(k => `  ${k}: ${JSON.stringify(c.before[k])} -> ${JSON.stringify(c.after[k])}`)].join("\n")
      }),
      ...stopped.map(s => `stop  ${timersByID.get(s.segmentID)?.path ?? s.segmentID}${s.note !== null ? `  (${s.note})` : ""}`),
      ...started.map(id => `start  ${taskRowByID(id) ? pathOfRow(taskRowByID(id)) : id}`),
    ]
    return [JSON.stringify({ changes, stops: stopped, starts: started }), JSON.stringify(summary), JSON.stringify(logs), lines.join("\n") || "Nothing would change"]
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
  stop [task]                 Stop its timer, or the only one running (--all)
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
  function parse(words) {
    const rest = [], options = {}
    for (let i = 0; i < words.length; i++) {
      const w = words[i]
      if (!w.startsWith("--")) { rest.push(w); continue }
      const name = w.slice(2)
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
  function details(e) {
    const f = []
    if (e.done) f.push("done")
    if (e.archived) f.push("archived")
    if (e.dueAt) f.push(`due ${localDT(e.dueAt)}`)
    if (e.estimatedMinutes) f.push(`${e.estimatedMinutes}m`)
    if (e.checklist.length) f.push(`${e.checklist.filter(i => i.done).length}/${e.checklist.length}`)
    return f.length ? `  (${f.join(", ")})` : ""
  }

  const commands = {
    status: [[], () => currentTimers().map(t => {
      const m = Math.floor((Date.now() - Date.parse(t.startedAt)) / 60000)
      return `${t.path}  ${Math.floor(m / 60)}:${pad(m % 60)}`
    }).join("\n") || "No timer is running"],
    list: [["category", "archived"], (words, opt) => {
      const q = words.join(" ").toLowerCase(), wanted = opt.category && category(opt.category).title
      return (db.tasks ?? []).map(makeTaskView)
        .filter(e => lineageRows(taskRowByID(e.id)).some(r => r.archivedAt !== null) === Boolean(opt.archived)
          && (!wanted || e.category === wanted) && e.path.toLowerCase().includes(q))
        .map(e => line(e) + details(e)).join("\n") || "No tasks"
    }],
    show: [[], words => {
      const e = task(words.join(" "))
      return [
        line(e) + details(e), e.category && `Category: ${e.category}`, e.daily && "Repeats every day",
        e.goal && `Goal: ${e.goal.targetAmount} ${e.goal.unitLabel}`, e.notes && `\n${e.notes}\n`,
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
    start: [[], words => { const e = task(words.join(" ")); start(e); return `Started  ${e.path}` }],
    stop: [["all"], (words, opt) => {
      const running = currentTimers()
      if (words.length) stop(words.join(" "))
      else if (opt.all || running.length === 1) stopAll()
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
    const [allowed, run] = commands[name], { rest, options } = parse(words)
    for (const o in options) if (!allowed.includes(o)) fail(`${name}: unknown option --${o}`)
    return run(rest, options)
  }

  return { usage, finish, hasCommand: name => Object.hasOwn(commands, name), command, output: v => JSON.stringify(copy(v)) }
})
