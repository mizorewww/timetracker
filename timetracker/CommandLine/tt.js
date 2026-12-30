// What `tt` runs scripts and commands in. The app sends a projection of every
// business table (`db` + `trash`), scripts mutate `db` directly or through
// views, and `finish()` diffs initial vs final rows into `{table, id, before, after}`.
(function (json, uuid, deterministicID) {
  "use strict"

  const parsed = JSON.parse(json)
  const state = parsed && Object.hasOwn(parsed, "state") ? parsed.state : parsed
  const fail = msg => { throw new Error(msg) }
  const copy = v => v == null ? null : (typeof v === "string" || typeof v === "boolean" || (typeof v === "number" && Number.isFinite(v))) ? v : JSON.parse(JSON.stringify(v))
  const copyRow = r => {
    const out = { ...r }
    for (const k in out) if (out[k] && typeof out[k] === "object") out[k] = JSON.parse(JSON.stringify(out[k]))
    return out
  }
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

  // MARK: Dates (native Date parsing & local ISO-8601 output with offset and ms)

  const pad = n => String(n).padStart(2, "0")
  function localISO(date) {
    const off = -date.getTimezoneOffset(), size = Math.abs(off)
    const local = new Date(date.getTime() + off * 60000).toISOString().slice(0, 23)
    return `${local}${off < 0 ? "-" : "+"}${pad(Math.floor(size / 60))}:${pad(size % 60)}`
  }
  const todayDayKey = () => { const d = new Date(); return `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}` }
  function parseDate(v, f, dayMode = null) {
    if (v == null) return null
    if (v instanceof Date) { if (isNaN(v)) fail(`${f}: not a date: ${v}`); return v }
    if (typeof v !== "string") fail(`${f}: not a date: ${v}`)
    const s = v.trim()
    if (/^\d{4}-\d\d-\d\d$/.test(s)) {
      if (!dayMode) fail(`${f}: time is required (e.g. "${s}T09:00"), got date only "${s}"`)
      const d = new Date(`${s}T${dayMode === "due" ? "23:59:00" : "00:00:00"}`)
      if (isNaN(d) || localISO(d).slice(0, 10) !== s) fail(`${f}: not a date: ${v}`)
      if (dayMode === "end") d.setDate(d.getDate() + 1)
      return d
    }
    if (/^\d{4}-\d\d-\d\d[T ]\d\d:\d\d(?::\d\d(?:\.\d+)?)?(?:[Zz]|[+-]\d\d:?\d\d)?$/.test(s)) {
      const hasTZ = /(?:[Zz]|[+-]\d\d:?\d\d)$/.test(s)
      const d = new Date(s.replace(" ", "T").replace(/([+-]\d\d)(\d\d)$/, "$1:$2"))
      if (!isNaN(d) && (hasTZ || localISO(d).slice(0, 10) === s.slice(0, 10))) return d
    }
    fail(`${f}: not a date: ${v}`)
  }
  const formatDate = (v, f, dayMode = null) => { const d = parseDate(v, f, dayMode); return d ? localISO(d) : null }
  const parseDueDate = v => formatDate(v, "dueAt", "due")
  const dayKey = (v, f) => localISO(parseDate(v, f, "start")).slice(0, 10)
  const sameDate = (a, b) => a === b || (typeof a === "string" && typeof b === "string" && Date.parse(a) === Date.parse(b))

  // MARK: Raw database tables (`db` and `trash`)

  const schemaList = state?.schema ?? [], schemaByName = new Map(schemaList.map(s => [s.name, s]))
  const unassigned = state?.unassignedTask ?? null
  const originalDB = new Map(), originalTrash = new Map(), originalIDByObject = new WeakMap()
  const db = {}, trash = {}

  // What was not read never looks empty: naming it is a mistake, and only what was read is compared.
  const { from: readFrom = null, to: readTo = null } = state?.read ?? {}
  const unread = what => fail(`${what} was not read. Add ${what.replace(/^\w+\./, "")} to --tables, or leave out --tables, --from and --to`)
  const readList = schemaList.filter(s => state.db[s.name])
  for (const s of schemaList) if (!state.db[s.name]) for (const [o, name] of [[db, "db"], [trash, "trash"]]) readOnly(o, s.name, () => unread(`${name}.${s.name}`), false)

  for (const s of readList) {
    const active = state.db[s.name], trashed = state.trash?.[s.name] ?? []
    const oA = new Map(), oT = new Map()
    for (const r of active) { oA.set(r.id, copyRow(r)); originalIDByObject.set(r, { table: s.name, id: r.id }) }
    for (const r of trashed) { oT.set(r.id, copyRow(r)); originalIDByObject.set(r, { table: s.name, id: r.id }) }
    originalDB.set(s.name, oA); originalTrash.set(s.name, oT)
    db[s.name] = active; trash[s.name] = trashed
  }
  Object.seal(db); Object.seal(trash)

  function assignID(table, row) {
    const uf = schemaByName.get(table)?.uniqueFields ?? []
    if (uf.length && uf.every(f => typeof row[f] === "string" && row[f])) return deterministicID(table, uf.map(f => row[f]))
    return uuid()
  }

  function upsertLogical(table, match, make, update) {
    const row = db[table].find(match)
    if (row) { update(row); return }
    db[table].push(make())
  }

  // MARK: Live views over `db`

  const SORT_STEP = 10
  const idMap = rows => new Map((rows ?? []).map(r => [r.id, r]))
  const byID = (rows, id, map) => map ? map.get(id) : rows?.find(r => r.id === id)
  const nextSortOrder = rows => rows.reduce((m, r) => (typeof r.sortOrder === "number" && r.sortOrder > m ? r.sortOrder : m), 0) + SORT_STEP
  // After the last subtask or line of text on the project page.
  const endOf = parentID => nextSortOrder([...(db.tasks ?? []).filter(r => r.parentID === parentID), ...(db.pageLines ?? []).filter(r => parentID !== null && r.projectID === parentID)])
  const templateByGenerated = () => new Map((db.taskRecurrenceOccurrences ?? []).map(o => [o.generatedTaskID, o.templateTaskID]))

  // Which task a repeating one means: `TaskRecurrenceFacts.workTaskID` in the app is the same rule.
  // On a day page that day's task, or the one named; elsewhere the latest, or the task itself once it no longer repeats.
  const isRepeating = id => (db.taskRecurrenceRules ?? []).some(r => r.templateTaskID === id && r.isEnabled)
  function workTaskID(id, day = null) {
    const all = db.taskRecurrenceOccurrences ?? [], template = all.find(o => o.generatedTaskID === id)?.templateTaskID ?? id
    if (day === null && !isRepeating(template)) return template
    return all.filter(o => o.templateTaskID === template && (day === null || o.occurrenceDayKey === day))
      .sort((a, b) => a.occurrenceDayKey < b.occurrenceDayKey ? 1 : -1)
      .find(o => byID(db.tasks, o.generatedTaskID))?.generatedTaskID ?? id
  }
  const workRow = row => isRepeating(row.id) ? byID(db.tasks, workTaskID(row.id)) : row

  function lineageRows(row, taskMap) {
    const line = [], seen = new Set()
    for (let cur = row; cur && !seen.has(cur.id); cur = cur.parentID ? byID(db.tasks, cur.parentID, taskMap) : undefined) {
      seen.add(cur.id); line.push(cur)
    }
    return line
  }
  const pathOfRow = (row, taskMap) => lineageRows(row, taskMap).map(r => r.title).reverse().join(" / ")
  function historyPathOf(taskID, sessionID, taskMap, sessionMap, occMap) {
    if (unassigned && taskID === unassigned.id) return unassigned.title
    const t = byID(db.tasks, occMap?.get(taskID) ?? taskID, taskMap) ?? byID(db.tasks, taskID, taskMap)
    return t ? pathOfRow(t, taskMap) : (byID(db.sessions, sessionID, sessionMap)?.titleSnapshot ?? "")
  }

  function subtreeTaskIDs(rootID) {
    const children = new Map()
    for (const r of db.tasks ?? []) if (r.parentID) {
      const list = children.get(r.parentID); if (list) list.push(r.id); else children.set(r.parentID, [r.id])
    }
    const ids = new Set([rootID]), stack = [rootID]
    while (stack.length) for (const id of children.get(stack.pop()) ?? []) if (!ids.has(id)) { ids.add(id); stack.push(id) }
    return ids
  }

  function makeLiveListProxy(readItems, writeItems) {
    const target = [], mutating = new Set(["push", "pop", "shift", "unshift", "splice", "reverse", "sort"])
    const refresh = () => { target.splice(0, target.length, ...readItems()); return target }
    const proxy = new Proxy(target, {
      get(_, prop) {
        if (typeof prop === "string" && mutating.has(prop)) {
          return (...args) => {
            const list = [...readItems()], res = list[prop](...args)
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
    readOnly(v, "current", () => (db.taskQuantityEntries ?? []).filter(x => x.quantityGoalID === row.id).reduce((s, x) => s + (x.amount ?? 0), 0))
    rw(v, "targetAmount", () => row.targetAmount, n => { if (!Number.isInteger(n)) fail("goal.targetAmount: expected a whole number"); row.targetAmount = n })
    rw(v, "unitLabel", () => row.unitLabel, s => { row.unitLabel = text(s, "goal.unitLabel") })
    return sealView(v, "goal")
  }

  const checkableRowByView = new WeakMap()
  function makeCheckableView(row, label) {
    const v = {}
    readOnly(v, "id", () => row.id)
    rw(v, "title", () => row.title, s => { row.title = text(s, `${label} title`) })
    rw(v, "done", () => Boolean(row.isCompleted), b => { row.isCompleted = flag(b, "done") })
    const proxy = sealView(v, label)
    checkableRowByView.set(proxy, row)
    return proxy
  }

  const sortedChecklistRows = taskID => {
    const rows = (db.checklistItems ?? []).filter(r => r.taskID === taskID)
    return new Set(rows.map(r => r.id)).size !== rows.length ? rows : rows.sort((a, b) => (a.sortOrder - b.sortOrder) || String(a.id).localeCompare(String(b.id)))
  }

  function replaceTaskChecklist(taskID, items) {
    if (!Array.isArray(items)) fail("checklist: expected an array")
    const prev = sortedChecklistRows(taskID), prevIDs = prev.map(r => r.id), prevByID = idMap(prev), origCL = originalDB.get("checklistItems")
    let order = nextSortOrder(prev)
    const resolved = items.map(item => {
      if (typeof item === "string") { const r = { id: uuid(), taskID, title: item, isCompleted: false, sortOrder: order }; order += SORT_STEP; return r }
      if (!item || typeof item !== "object" || Array.isArray(item)) fail("checklist item: expected an object or string")
      const backed = checkableRowByView.get(item)
      if (backed && backed.taskID === taskID) return backed
      if (typeof item.id === "string" && prevByID.has(item.id)) return prevByID.get(item.id)
      checkFields(item, ["id", "title", "done"], "checklist item")
      const id = typeof item.id === "string" ? item.id : uuid(), orig = origCL?.get(id)
      const r = { ...(orig ? copyRow(orig) : { id }), taskID, title: text(item.title, "checklistItem title"), isCompleted: flag(item.done ?? false, "done"), sortOrder: order }
      order += SORT_STEP; return r
    })
    const nextIDs = new Set(resolved.map(r => r.id))
    if (nextIDs.size === resolved.length) {
      const keptPrev = prevIDs.filter(id => nextIDs.has(id)), keptNext = resolved.filter(r => prevByID.has(r.id)).map(r => r.id)
      if (prevByID.size !== prev.length || keptPrev.length !== keptNext.length || keptPrev.some((id, i) => id !== keptNext[i])
        || resolved.some((r, i) => i > 0 && r.sortOrder <= resolved[i - 1].sortOrder)) resolved.forEach((r, i) => { r.sortOrder = (i + 1) * SORT_STEP })
    }
    db.checklistItems = db.checklistItems.filter(r => r.taskID !== taskID).concat(resolved)
  }

  const setCompleted = (row, done) => { row.completedAt = done ? (row.completedAt ?? localISO(new Date())) : null }

  function makeTaskView(row) {
    const v = {}
    readOnly(v, "id", () => row.id)
    readOnly(v, "path", () => pathOfRow(row))
    readOnly(v, "category", () => {
      const a = (db.taskCategoryAssignments ?? []).find(x => x.taskID === lineageRows(row).at(-1).id)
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
      if (row.parentID !== next) row.sortOrder = endOf(next)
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
    rw(v, "remindAt", () => row.remindAt, val => { row.remindAt = formatDate(val, "remindAt") })
    rw(v, "startDay", () => row.startDayKey, val => { row.startDayKey = val == null ? null : dayKey(val, "startDay") })
    rw(v, "completed", () => workRow(row).completedAt !== null, val => setCompleted(workRow(row), flag(val, "completed")))
    rw(v, "archived", () => row.archivedAt !== null, val => {
      row.archivedAt = flag(val, "archived") ? (row.archivedAt ?? localISO(new Date())) : null
    })
    rw(v, "goal",
      () => { const g = (db.taskQuantityGoals ?? []).find(x => x.taskID === row.id); return g ? makeGoalView(g) : null },
      val => {
        if (val == null) { db.taskQuantityGoals = db.taskQuantityGoals.filter(g => g.taskID !== row.id); return }
        checkFields(val, ["targetAmount", "unitLabel"], "goal")
        if (!Number.isInteger(val.targetAmount)) fail("goal.targetAmount: expected a whole number")
        const unitLabel = text(val.unitLabel, "goal.unitLabel"), base = { taskID: row.id, targetAmount: val.targetAmount, unitLabel }
        upsertLogical("taskQuantityGoals", g => g.taskID === row.id,
          () => ({ id: assignID("taskQuantityGoals", base), ...base }),
          g => { g.targetAmount = val.targetAmount; g.unitLabel = unitLabel }
        )
      }
    )
    rw(v, "daily",
      () => (db.taskRecurrenceRules ?? []).find(r => r.templateTaskID === row.id)?.isEnabled === true,
      val => {
        const next = flag(val, "daily")
        if (!next && !db.taskRecurrenceRules.some(r => r.templateTaskID === row.id)) return
        const base = { templateTaskID: row.id, cadence: "daily", startDayKey: todayDayKey(), timeZoneIdentifier: state?.timeZoneIdentifier ?? "UTC", isEnabled: true }
        upsertLogical("taskRecurrenceRules", r => r.templateTaskID === row.id,
          () => ({ id: assignID("taskRecurrenceRules", base), ...base }),
          r => { r.isEnabled = next }
        )
      }
    )
    rw(v, "checklist",
      () => makeLiveListProxy(() => sortedChecklistRows(row.id).map(r => makeCheckableView(r, "checklistItem")), items => replaceTaskChecklist(row.id, items)),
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

  function makeHistoryEntry(seg, sessionMap, taskMap, occMap, fromMs = null, toMs = null) {
    const v = {}
    readOnly(v, "id", () => seg.id)
    readOnly(v, "sessionID", () => seg.sessionID)
    rw(v, "taskID", () => seg.taskID, val => {
      const t = timedTask(val), next = t.id
      if (next === seg.taskID) return
      const session = byID(db.sessions, seg.sessionID, sessionMap), title = t.title
      if ((db.segments ?? []).some(s => s.sessionID === seg.sessionID && s.id !== seg.id)) {
        const sid = uuid(), created = { id: sid, taskID: next, titleSnapshot: title, source: seg.source, note: null }
        db.sessions.push(created); sessionMap?.set(sid, created)
        seg.sessionID = sid; seg.taskID = next
      } else {
        seg.taskID = next
        if (session) { session.taskID = next; session.titleSnapshot = title }
      }
    })
    readOnly(v, "path", () => historyPathOf(seg.taskID, seg.sessionID, taskMap, sessionMap, occMap))
    rw(v, "startedAt", () => seg.startedAt, val => { seg.startedAt = formatDate(val, "startedAt") })
    rw(v, "endedAt", () => seg.endedAt, val => { seg.endedAt = val == null ? null : formatDate(val, "endedAt") })
    readOnly(v, "minutes", () => {
      const start = Date.parse(seg.startedAt), end = seg.endedAt ? Date.parse(seg.endedAt) : Date.now()
      return Math.round(Math.max(0, (toMs !== null ? Math.min(end, toMs) : end) - (fromMs !== null ? Math.max(start, fromMs) : start)) / 6000) / 10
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
  function writeQuickStart(refs) {
    if (!Array.isArray(refs)) fail("quickStart: expected an array of tasks or IDs")
    const origPref = [...(originalDB.get("syncedPreferences")?.values() ?? [])].find(x => x.key === "QuickStartTaskIDs")
    const existing = new Set([...readQuickStart(), ...(Array.isArray(origPref?.value) ? origPref.value : [])])
    const cleaned = refs.map(ref => (typeof ref === "string" && existing.has(ref)) ? ref : task(ref).id)
    upsertLogical("syncedPreferences", x => x.key === "QuickStartTaskIDs",
      () => ({ id: uuid(), key: "QuickStartTaskIDs", value: cleaned }),
      x => { x.value = cleaned }
    )
  }
  const quickStartProxy = makeLiveListProxy(readQuickStart, writeQuickStart)

  const starts = [], stops = [], logs = []
  const currentTimers = () => {
    const open = (db.segments ?? []).filter(s => s.endedAt === null)
    if (!open.length) return []
    const sessionMap = idMap(db.sessions), taskMap = idMap(db.tasks), occMap = templateByGenerated()
    return open.filter(s => sessionMap.has(s.sessionID) && (taskMap.has(s.taskID) || s.taskID === unassigned?.id))
      .sort((a, b) => (Date.parse(a.startedAt) - Date.parse(b.startedAt)) || a.id.localeCompare(b.id))
      .map(s => Object.freeze({ id: s.id, taskID: s.taskID, path: historyPathOf(s.taskID, s.sessionID, taskMap, sessionMap, occMap), startedAt: s.startedAt }))
  }

  const listed = (ms, name) => ms.slice(0, 8).map(e => `${e.id} ${name(e)}`).join("; ")
  function find(ref, all, what, name) {
    if (ref && typeof ref === "object") ref = ref.id
    const wanted = String(ref ?? "").trim().toLowerCase()
    if (!wanted) fail(`${what}: expected an ID, a path or a title`)
    for (const test of [
      e => e.id.toLowerCase() === wanted, e => name(e).toLowerCase() === wanted,
      e => e.title.toLowerCase() === wanted, e => wanted.length >= 4 && e.id.toLowerCase().startsWith(wanted),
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
  function timedTask(ref) {
    const raw = ref && typeof ref === "object" ? ref.id : ref
    const wanted = String(raw ?? "").trim().toLowerCase()
    if (unassigned && wanted && (wanted === unassigned.id.toLowerCase() || wanted === unassigned.title.toLowerCase())) {
      return { id: unassigned.id, title: null, path: unassigned.title }
    }
    return task(ref)
  }
  const category = ref => find(ref, (db.taskCategories ?? []).map(makeCategoryView), "categories", e => e.title)

  function addTask(values) {
    const order = ["title", "parentID", "categoryID", "notes", "estimatedMinutes", "dueAt", "remindAt", "startDay", "goal", "daily", "checklist", "completed", "archived"]
    checkFields(values, order, "addTask")
    const row = { id: uuid(), title: "", parentID: null, sortOrder: endOf(null), colorHex: null, iconName: null, estimatedSeconds: null, startDayKey: null, dueAt: null, remindAt: null, notes: null, completedAt: null, archivedAt: null }
    db.tasks.push(row)
    const view = makeTaskView(row)
    for (const k of order) if (Object.hasOwn(values, k) && values[k] !== undefined) view[k] = values[k]
    return view
  }
  function addCategory(values) {
    checkFields(values, ["title"], "addCategory")
    const row = { id: uuid(), title: text(values.title, "category title"), colorHex: null, iconName: null, includesInForecast: true, sortOrder: nextSortOrder(db.taskCategories ?? []) }
    db.taskCategories.push(row); return makeCategoryView(row)
  }
  function addInboxItem(title) {
    const row = { id: uuid(), title: text(title, "inbox item"), notes: null, isCompleted: false, sortOrder: nextSortOrder((db.inboxItems ?? []).filter(i => !i.isCompleted)), completedAt: null, trackedTaskID: null }
    db.inboxItems.push(row); return makeCheckableView(row, "inboxItem")
  }
  function addHistory(values) {
    checkFields(values, ["task", "from", "to", "note"], "addHistory")
    for (const k of ["task", "from", "to"]) if (values[k] == null) fail(`addHistory: ${k} is required`)
    const t = timedTask(values.task), startedAt = formatDate(values.from, "from"), endedAt = formatDate(values.to, "to")
    const sid = uuid(), seg = { id: uuid(), sessionID: sid, taskID: t.id, startedAt, endedAt, source: "manual" }
    db.sessions.push({ id: sid, taskID: t.id, titleSnapshot: t.title, source: "manual", note: (values.note == null || values.note === "") ? null : text(values.note, "note") })
    db.segments.push(seg)
    return makeHistoryEntry(seg, null, null, templateByGenerated())
  }

  // MARK: Day pages

  const LINE_KINDS = ["text", "heading", "task"]
  const lineRowByView = new WeakMap()
  const lineKind = v => LINE_KINDS.includes(v) ? v : fail(`kind: expected ${LINE_KINDS.join(", ")}`)
  const sortedDayLineRows = key => (db.pageLines ?? []).filter(r => r.dayKey === key && !r.projectID)
    .sort((a, b) => (a.sortOrder - b.sortOrder) || String(a.id).localeCompare(String(b.id)))

  // As `PageLine.isCompleted` and `setCompleted` in the app: a tick is the task's own, unless the
  // line names a step or a repeating task that has none that day.
  const lineTask = row => row.taskID ? byID(db.tasks, workTaskID(row.taskID, row.dayKey)) : undefined
  const keepsOwnTick = (row, t) => !t || row.text.trim() !== "" || isRepeating(t.id)
  function setLineDone(row, done) {
    if (row.kind !== "task") { if (done) fail("done: only a task line can be done"); return }
    const t = lineTask(row), own = keepsOwnTick(row, t)
    if (own) setCompleted(row, done)
    if (t && !(own && done)) setCompleted(t, done)
  }

  function makeDayLineView(row) {
    const v = {}
    readOnly(v, "id", () => row.id)
    readOnly(v, "dayKey", () => row.dayKey)
    rw(v, "kind", () => row.kind, val => { row.kind = lineKind(val) })
    rw(v, "text", () => row.text, val => { row.text = text(val ?? "", "text") })
    rw(v, "task", () => { const t = byID(db.tasks, row.taskID); return t ? pathOfRow(t) : null }, val => {
      row.taskID = val == null ? null : task(val).id
      if (row.taskID) row.kind = "task"
    })
    rw(v, "startsAt", () => row.startsAt, val => { row.startsAt = formatDate(val, "startsAt") })
    rw(v, "minutes", () => row.minutes, val => { row.minutes = val ?? null })
    rw(v, "reason", () => row.reason, val => { row.reason = (val == null || val === "") ? null : text(val, "reason") })
    rw(v, "done", () => {
      const t = lineTask(row)
      return row.kind === "task" && ((keepsOwnTick(row, t) && row.completedAt !== null) || (t?.completedAt ?? null) !== null)
    }, val => setLineDone(row, flag(val, "done")))
    const proxy = sealView(v, "day line")
    lineRowByView.set(proxy, row)
    return proxy
  }

  function replaceDayLines(key, items) {
    if (!Array.isArray(items)) fail("day: expected an array")
    const prev = sortedDayLineRows(key), order = ["kind", "text", "task", "startsAt", "minutes", "reason", "done"]
    let next = nextSortOrder(prev)
    const rows = items.map(item => {
      const backed = item && typeof item === "object" ? lineRowByView.get(item) : null
      if (backed) {
        if (backed.startsAt && backed.dayKey !== key) {
          const at = new Date(backed.startsAt), [y, m, d] = key.split("-").map(Number)
          at.setFullYear(y, m - 1, d); backed.startsAt = localISO(at)
        }
        backed.dayKey = key; return backed
      }
      const values = typeof item === "string" ? { text: item } : item
      checkFields(values, order, "day line")
      const row = { id: uuid(), dayKey: key, projectID: null, kind: "text", text: "", taskID: null, startsAt: null, minutes: null, reason: null, completedAt: null, sortOrder: next }
      next += SORT_STEP
      const view = makeDayLineView(row)
      for (const k of order) if (values[k] !== undefined) view[k] = values[k]
      return row
    })
    if (rows.some((r, i) => i > 0 && r.sortOrder <= rows[i - 1].sortOrder)) rows.forEach((r, i) => { r.sortOrder = (i + 1) * SORT_STEP })
    const gone = new Set([...prev, ...rows].map(r => r.id))
    db.pageLines = db.pageLines.filter(r => !gone.has(r.id)).concat(rows)
  }

  function day(date) {
    const key = date == null ? todayDayKey() : dayKey(date, "day")
    return makeLiveListProxy(() => sortedDayLineRows(key).map(makeDayLineView), items => replaceDayLines(key, items))
  }

  function restore(ref) {
    if (ref && typeof ref === "object") ref = ref.id
    const wanted = String(ref ?? "").trim().toLowerCase()
    if (!wanted) fail("restore: expected an ID from trash")
    if (readList.length < schemaList.length || !state.trash) fail("restore: needs the whole database. Leave out --tables, --from and --to")
    const all = schemaList.flatMap(s => (trash[s.name] ?? []).map(row => ({ table: s.name, row })))
    let hits = all.filter(x => x.row.id.toLowerCase() === wanted)
    if (!hits.length && wanted.length >= 4) hits = all.filter(x => x.row.id.toLowerCase().startsWith(wanted))
    if (hits.length !== 1) fail(hits.length ? `"${ref}" matches several trashed rows: ${hits.slice(0, 8).map(h => `${h.table} ${h.row.id}`).join("; ")}` : `"${ref}" matches nothing in trash`)
    const { table: rootTable, row: root } = hits[0], rootMs = Date.parse(root.deletedAt)
    const sameDel = r => r.deletedAt && Number.isFinite(rootMs) && Math.abs(Date.parse(r.deletedAt) - rootMs) <= 100
    const restored = new Map(schemaList.map(s => [s.name, new Set()]))
    const live = new Map(schemaList.map(s => [s.name, new Set((db[s.name] ?? []).map(r => r.id))]))
    const uniq = new Map(schemaList.map(s => [s.name, new Set(s.uniqueFields.length ? (db[s.name] ?? []).map(r => s.uniqueFields.map(f => r[f]).join("|")) : [])]))
    const bring = (tbl, row) => {
      const s = schemaByName.get(tbl), key = s.uniqueFields.length ? s.uniqueFields.map(f => row[f]).join("|") : null
      if (live.get(tbl).has(row.id) || (key && uniq.get(tbl).has(key))) return false
      db[tbl].push(row); live.get(tbl).add(row.id); restored.get(tbl).add(row.id); if (key) uniq.get(tbl).add(key)
      trash[tbl] = trash[tbl].filter(x => x.id !== row.id); return true
    }
    bring(rootTable, root)
    if (rootTable === "segments" && !live.get("sessions").has(root.sessionID)) {
      const s = (trash.sessions ?? []).find(x => x.id === root.sessionID && sameDel(x)); if (s) bring("sessions", s)
    }
    for (let grew = true; grew;) {
      grew = false
      for (const s of schemaList) {
        for (const row of [...(trash[s.name] ?? [])]) {
          if (sameDel(row) && s.references.some(r => row[r.field] && restored.get(r.table).has(row[r.field]))
            && s.references.every(r => !row[r.field] || row[r.field] === r.placeholder || live.get(r.table).has(row[r.field])) && bring(s.name, row)) grew = true
        }
      }
    }
    return root
  }

  function start(ref, options) {
    let alongside = false
    if (options !== undefined) {
      checkFields(options, ["alongside"], "start")
      if (options.alongside !== undefined) alongside = flag(options.alongside, "alongside")
    }
    const taskID = timedTask(ref).id
    if (!alongside) starts.length = 0
    if (!starts.some(s => s.taskID === taskID)) starts.push({ taskID, alongside })
  }
  function stop(ref, note) {
    const { id, path } = timedTask(ref)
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
    if (fromMs !== null && toMs !== null && fromMs >= toMs) fail(`history: "from" (${options.from}) must be before "to" (${options.to})`)
    if ((readFrom && !(fromMs >= Date.parse(readFrom))) || (readTo && !(toMs !== null && toMs <= Date.parse(readTo)))) {
      fail(`history: only ${readFrom ?? "the beginning"} to ${readTo ?? "now"} was read. Ask for a time in it, or change --from and --to`)
    }
    const allowed = options.task != null ? subtreeTaskIDs(timedTask(options.task).id) : null
    const nowMs = Date.now(), matched = []
    for (const s of db.segments ?? []) {
      if (allowed && !allowed.has(s.taskID)) continue
      const startMs = Date.parse(s.startedAt), endMs = s.endedAt ? Date.parse(s.endedAt) : Math.max(nowMs, startMs)
      if ((toMs === null || startMs < toMs) && (fromMs === null || endMs > fromMs)) matched.push([s, startMs])
    }
    matched.sort((a, b) => (a[1] - b[1]) || String(a[0].id ?? "").localeCompare(String(b[0].id ?? "")))
    const sessionMap = idMap(db.sessions), taskMap = idMap(db.tasks), occMap = templateByGenerated()
    return Object.freeze(matched.map(([s]) => makeHistoryEntry(s, sessionMap, taskMap, occMap, fromMs, toMs)))
  }

  readOnly(globalThis, "db", () => db, true, true)
  readOnly(globalThis, "trash", () => state.trash ? trash : unread("trash"), true, true)
  readOnly(globalThis, "tasks", () => Object.freeze((db.tasks ?? []).map(makeTaskView)), true, true)
  readOnly(globalThis, "categories", () => Object.freeze((db.taskCategories ?? []).map(makeCategoryView)), true, true)
  readOnly(globalThis, "timers", () => Object.freeze(currentTimers()), true, true)
  readOnly(globalThis, "inbox", () => Object.freeze(
    (db.inboxItems ?? []).filter(i => !i.isCompleted).sort((a, b) => (a.sortOrder - b.sortOrder) || a.id.localeCompare(b.id)).map(r => makeCheckableView(r, "inboxItem"))
  ), true, true)
  rw(globalThis, "quickStart", () => quickStartProxy, writeQuickStart, true)

  const log = (...vals) => { logs.push(vals.map(v => typeof v === "string" ? v : JSON.stringify(v) ?? String(v)).join(" ")) }
  const globals = { task, category, addTask, addCategory, start, stop, stopAll, addInboxItem, history, addHistory, day, restore, console: { log } }
  for (const name in globals) readOnly(globalThis, name, () => globals[name], true, true)

  // MARK: Diffing `finish()`

  function finish() {
    const changes = [], nowISO = localISO(new Date())
    let segsBySession = null
    const sessionSegs = id => {
      if (!segsBySession) {
        segsBySession = new Map()
        for (const seg of db.segments ?? []) if (seg && typeof seg.sessionID === "string") {
          const list = segsBySession.get(seg.sessionID); if (list) list.push(seg); else segsBySession.set(seg.sessionID, [seg])
        }
      }
      return segsBySession.get(id) ?? []
    }
    const roHint = (table, field) => (table === "sessions" && (field === "startedAt" || field === "endedAt")) ? " (edit via history() or db.segments instead)" : ""

    for (const s of readList) {
      const table = s.name, rows = db[table]
      if (!Array.isArray(rows)) fail(`db.${table}: expected an array`)
      const allowed = new Set(s.fields), roSet = new Set(s.readOnlyFields), dateSet = new Set(s.dateFields)
      const writable = s.fields.filter(f => !roSet.has(f)), writableList = writable.join(", ")
      const origMap = originalDB.get(table), trashMap = originalTrash.get(table), seen = new Set()
      const hasCompletion = table === "inboxItems" || table === "checklistItems"
      const norm = (id, f, raw) => dateSet.has(f) ? (raw == null ? null : formatDate(raw, `${table} (${id}).${f}`, f === "dueAt" ? "due" : null)) : copy(raw)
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
        const orig = origMap.get(id), trashed = orig ? null : trashMap.get(id)
        for (const k in row) {
          if (k === "deletedAt" && trashed) continue
          if (!allowed.has(k)) fail(`${table} (${id}).${k}: unknown field. Writable fields: ${writableList}`)
        }

        if (orig) {
          for (const ro of s.readOnlyFields) {
            if (row[ro] === orig[ro]) continue
            const val = dateSet.has(ro) && row[ro] != null ? formatDate(row[ro], `${table} (${id}).${ro}`) : row[ro]
            if (!sameField(ro, val, orig[ro])) fail(`${table} (${id}).${ro}: read-only field cannot be changed${roHint(table, ro)}. Writable fields: ${writableList}`)
          }
          const before = {}, after = {}
          let changed = false
          for (const f of writable) {
            const raw = row[f] === undefined ? null : row[f]
            if (raw === orig[f] && (raw === null || typeof raw !== "object")) continue
            const curr = norm(id, f, raw)
            if (!sameField(f, orig[f], curr)) { before[f] = orig[f]; after[f] = curr; changed = true }
          }
          if (hasCompletion && Object.hasOwn(after, "isCompleted") && !Object.hasOwn(after, "completedAt")) {
            const autoAt = after.isCompleted ? nowISO : null
            if (!sameDate(orig.completedAt, autoAt)) { before.completedAt = orig.completedAt; after.completedAt = autoAt }
          }
          if (changed) changes.push({ table, id, before, after })
        } else {
          for (const ro of trashed ? [...s.readOnlyFields, "deletedAt"] : s.readOnlyFields) {
            if (ro === "id" || row[ro] === undefined) continue
            if (!trashed && table === "sessions" && (ro === "startedAt" || ro === "endedAt")) {
              const segs = sessionSegs(id)
              if (segs.length) {
                const rawVal = row[ro] == null ? null : formatDate(row[ro], `${table} (${id}).${ro}`)
                const bound = ro === "startedAt"
                  ? segs.reduce((m, g) => Math.min(m, parseDate(g.startedAt, "startedAt").getTime()), Infinity)
                  : (segs.some(g => g.endedAt == null) ? null : segs.reduce((m, g) => Math.max(m, parseDate(g.endedAt, "endedAt").getTime()), -Infinity))
                if ((bound === null && rawVal === null) || (bound !== null && rawVal !== null && Date.parse(rawVal) === bound)) continue
              }
            }
            if (trashed) {
              const isD = dateSet.has(ro) || ro === "deletedAt"
              const val = isD && row[ro] != null ? formatDate(row[ro], `${table} (${id}).${ro}`) : row[ro]
              if (isD ? sameDate(val, trashed[ro]) : same(val, trashed[ro])) continue
            }
            fail(`${table} (${id}).${ro}: read-only field cannot be changed${roHint(table, ro)}. Writable fields: ${writableList}`)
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
    return [JSON.stringify({ changes, stops: [...stopMap.values()], starts }), JSON.stringify(logs)]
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
  start <task>                Start its timer, stopping others (--alongside to keep running)
  stop [task]                 Stop its timer, or the only one running (--all, --note <text>)
  history [task]              Time records (today by default, all time with a task; --from, --to)
  inbox [title]               List the Inbox, or add to it
  undo                        Undo the last change written by tt
  js [script]                 Run JavaScript on the database, from the argument
                              or standard input (--tables, --from, --to)
  skill                       Instructions for AI agents, as a SKILL.md

<task> is a path ("Work / Paper"), a title, or the start of an ID.
--dry-run checks everything and writes nothing.
--read-only refuses any change.`

  const flags = ["all", "alongside", "archived", "undo"]
  function parse(words, cmdName, allowed) {
    const rest = [], options = {}, available = [...allowed, "dry-run", "read-only"].map(x => `--${x}`).join(", ")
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
    if (e.completed ?? workRow(e).completedAt !== null) f.push("completed")
    if (e.archived ?? e.archivedAt !== null) f.push("archived")
    if (e.dueAt) f.push(`due ${localDT(e.dueAt)}`)
    const est = e.estimatedMinutes ?? (e.estimatedSeconds == null ? 0 : Math.round(e.estimatedSeconds / 60))
    if (est) f.push(`${est}m`)
    const c = checkCounts === undefined ? (e.checklist.length ? [e.checklist.filter(i => i.done).length, e.checklist.length] : null) : checkCounts
    if (c) f.push(`${c[0]}/${c[1]}`)
    return f.length ? `  (${f.join(", ")})` : ""
  }

  const TASKS = ["tasks", "taskRecurrenceRules", "taskRecurrenceOccurrences", "checklistItems"]
  const DETAILS = [...TASKS, "taskCategories", "taskCategoryAssignments"]
  const TIMERS = ["tasks", "sessions", "segments", "taskRecurrenceOccurrences"]
  function historyQuery(words, opt) {
    const today = !opt.from && !opt.to && !words.length ? todayDayKey() : null
    return { from: opt.from ?? today, to: opt.to ?? today, task: words.length ? words.join(" ") : null }
  }

  // The options, the work and the tables of each command.
  const commands = {
    status: [[], () => currentTimers().map(t => {
      const m = Math.floor((Date.now() - Date.parse(t.startedAt)) / 60000)
      return `${t.path}  ${Math.floor(m / 60)}:${pad(m % 60)}`
    }).join("\n") || "No timer is running", TIMERS],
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
    }, DETAILS],
    show: [[], words => {
      const e = task(words.join(" "))
      return [
        line(e) + details(e), e.category && `Category: ${e.category}`, e.daily && "Repeats every day",
        e.goal && `Goal: ${e.goal.current}/${e.goal.targetAmount} ${e.goal.unitLabel}`, e.notes && `\n${e.notes}\n`,
        ...e.checklist.map((i, idx) => `${idx + 1}. [${i.done ? "x" : " "}] ${i.title}`),
      ].filter(Boolean).join("\n")
    }, [...DETAILS, "taskQuantityGoals", "taskQuantityEntries"]],
    add: [Object.keys(editors), (words, opt) => {
      const e = addTask({ title: words.join(" ") }); for (const k in opt) editors[k](e, opt[k]); return line(e) + details(e)
    }, [...DETAILS, "pageLines"]],
    set: [Object.keys(editors), (words, opt) => {
      const e = task(words.join(" "))
      if (!Object.keys(opt).length) fail("Nothing to change. See tt help")
      for (const k in opt) editors[k](e, opt[k]); return line(e) + details(e)
    }, [...DETAILS, "pageLines"]],
    check: [["add", "undo"], ([ref, ...words], opt) => {
      const e = task(ref), wanted = words.join(" ")
      if (opt.add) e.checklist.push({ title: opt.add, done: false })
      else {
        const ms = e.checklist.filter((i, idx) => String(idx + 1) === wanted || i.title === wanted)
        if (ms.length !== 1) fail(`${ms.length ? "Several items match" : "No item matches"} "${wanted}"`)
        ms[0].done = !opt.undo
      }
      return e.checklist.map((i, idx) => `${idx + 1}. [${i.done ? "x" : " "}] ${i.title}`).join("\n")
    }, TASKS],
    archive: [[], words => { const e = task(words.join(" ")); e.archived = true; return `Archived  ${line(e)}` }, TASKS],
    restore: [[], words => { const e = task(words.join(" ")); e.archived = false; return `Restored  ${line(e)}` }, TASKS],
    start: [["alongside"], (words, opt) => {
      const e = timedTask(words.join(" ")), alongside = Boolean(opt.alongside)
      start(e, { alongside })
      const dailyChildIDs = new Set((db.taskRecurrenceOccurrences ?? []).filter(o => o.templateTaskID === e.id).map(o => o.generatedTaskID))
      const others = currentTimers().filter(t => t.taskID !== e.id && !dailyChildIDs.has(t.taskID))
      if (!others.length) return `Started  ${e.path}`
      return `Started  ${e.path}\n${alongside ? "Still running: " : "Stopped  "}${others.map(t => t.path).join(", ")}`
    }, TIMERS],
    stop: [["all", "note"], (words, opt) => {
      const running = currentTimers(), note = opt.note ?? null
      if (words.length) stop(words.join(" "), note)
      else if (opt.all || running.length === 1) { for (const t of running) stops.push({ segmentID: t.id, note }) }
      else fail(running.length ? "Several timers are running. Name a task, or use --all" : "No timer is running")
      const ids = new Set(stops.map(s => s.segmentID))
      return running.filter(t => ids.has(t.id)).map(t => `Stopped  ${t.path}`).join("\n") || "No timer is running"
    }, TIMERS],
    history: [["from", "to"], (words, opt) => {
      const q = historyQuery(words, opt), list = history(q)
      if (!list.length) {
        const range = q.from && q.to ? (q.from === q.to ? q.from : `${q.from}..${q.to}`) : (q.from ? `since ${q.from}` : (q.to ? `until ${q.to}` : "all time"))
        return `No time records (${range}${q.task ? `, task "${q.task}"` : ""})`
      }
      return list.map(e => {
        const s = localISO(new Date(e.startedAt)), end = e.endedAt ? localISO(new Date(e.endedAt)) : null, day = s.slice(0, 10)
        const endStr = end ? (end.slice(0, 10) === day ? end.slice(11, 16) : end.slice(0, 16).replace("T", " ")) : "now"
        return `${day} ${s.slice(11, 16)}-${endStr}  ${formatDuration(e.minutes)}  ${e.path}${e.note ? `  (${e.note})` : ""}`
      }).join("\n")
    }, TIMERS],
    inbox: [[], words => words.length ? (addInboxItem(words.join(" ")), `Added  ${words.join(" ")}`) : (inbox.map(i => i.title).join("\n") || "The Inbox is empty"), ["inboxItems"]],
  }

  // What to ask the app for. A script gets everything unless it says what it needs.
  function reads(name, words) {
    const isScript = name === "js", { rest, options } = parse(words, name, isScript ? ["from", "to", "tables"] : commands[name][0])
    const query = name === "history" ? historyQuery(rest, options) : isScript ? options : {}
    const listed = isScript ? options.tables?.split(",").map(t => t.trim()).filter(Boolean) : commands[name][2]
    const isWhole = isScript && !Object.keys(options).length
    return JSON.stringify({
      rest,
      read: isWhole ? undefined : {
        tables: listed?.filter(t => t !== "trash"), trash: Boolean(listed?.includes("trash")),
        from: ["status", "start", "stop"].includes(name) ? localISO(new Date()) : formatDate(query.from, "from", "start"),
        to: formatDate(query.to, "to", "end"),
      },
    })
  }

  return {
    usage, finish, reads,
    hasCommand: name => Object.hasOwn(commands, name),
    command(name, words) { const [allowed, run] = commands[name], { rest, options } = parse(words, name, allowed); return run(rest, options) },
    output: v => JSON.stringify(copy(v)),
  }
})
