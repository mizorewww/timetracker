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

  // A value that is set goes to the app even when it is the one that was read: what else the script
  // changes can give it another meaning, and only the app knows.
  const setFields = new WeakMap()
  function track(row) {
    const fields = new Set(), tracked = new Proxy(row, { set(target, f, value) { fields.add(f); target[f] = value; return true } })
    setFields.set(tracked, fields)
    return tracked
  }
  const isSet = (row, field) => setFields.get(row)?.has(field) === true
  // What is in the trash can be changed once `restore` has brought it back.
  const restoredRows = new WeakSet()
  function lock(row, table) {
    const locked = new Proxy(row, { set(target, f, value) {
      if (!restoredRows.has(locked)) fail(`trash.${table} (${row.id}).${String(f)}: read-only. Change what restore("${row.id}") returns`)
      target[f] = value; return true
    } })
    return locked
  }

  // MARK: Raw database tables (`db` and `trash`)

  const schemaList = state?.schema ?? [], schemaByName = new Map(schemaList.map(s => [s.name, s]))
  const unassigned = state?.unassignedTask ?? null
  const originalDB = new Map(), originalTrash = new Map(), originalIDByObject = new WeakMap()
  const db = {}, trash = {}

  // What was not read never looks empty: naming it is a mistake, and only what was read is compared.
  const { from: readFrom = null, to: readTo = null } = state?.read ?? {}
  const unread = what => fail(`${what} was not read. Add ${what.replace(/^\w+\./, "")} to --tables, or leave out --tables, --from and --to`)
  const readList = schemaList.filter(s => state.db[s.name])
  for (const s of schemaList) if (!state.db[s.name]) for (const [o, name] of [[db, "db"], [trash, "trash"]]) {
    const refuse = () => unread(`${name}.${s.name}`)
    Object.defineProperty(o, s.name, { get: refuse, set: refuse })
  }

  const rowsRead = new Map(), trashRows = new Map()
  for (const s of readList) {
    const active = state.db[s.name].map(track), trashed = (state.trash?.[s.name] ?? []).map(r => lock(r, s.name))
    rowsRead.set(s.name, [...active])
    const oA = new Map(), oT = new Map()
    for (const r of active) { oA.set(r.id, copyRow(r)); originalIDByObject.set(r, { table: s.name, id: r.id }) }
    for (const r of trashed) { oT.set(r.id, copyRow(r)); originalIDByObject.set(r, { table: s.name, id: r.id }) }
    originalDB.set(s.name, oA); originalTrash.set(s.name, oT)
    let rows = withIDs(s.name, active)
    rw(db, s.name, () => rows, next => { rows = Array.isArray(next) ? withIDs(s.name, next) : next })
    trashRows.set(s.name, Object.freeze(trashed))
    rw(trash, s.name, () => trashRows.get(s.name), () => fail(`trash.${s.name}: read-only. restore(id) brings a row back`))
  }
  Object.seal(db); Object.seal(trash)

  const hasKey = (table, row) => schemaByName.get(table).uniqueFields.every(f => typeof row[f] === "string" && row[f])
  function assignID(table, row) {
    const uf = schemaByName.get(table).uniqueFields
    if (!uf.length || !hasKey(table, row)) return uuid()
    // One that was deleted comes back, or it would hide behind the new one.
    return state.trash?.[table]?.find(r => uf.every(f => r[f] === row[f]))?.id ?? deterministicID(table, uf.map(f => row[f]))
  }
  // A pushed row has its id at once, so that the next one can name it.
  function withIDs(table, rows) {
    return Object.defineProperty(rows, "push", {
      configurable: true, writable: true,
      value: (...added) => {
        for (const r of added) if (r && typeof r === "object" && r.id == null && hasKey(table, r)) {
          r.id = assignID(table, r)
          // A goal in the place of one that this script took out counts from zero.
          if (table === "taskQuantityGoals" && originalDB.get(table).has(r.id)) {
            db.taskQuantityEntries = db.taskQuantityEntries.filter(e => ![r.taskID, workID(r.taskID)].includes(e.taskID) || !originalDB.get("taskQuantityEntries").has(e.id))
          }
        }
        return Array.prototype.push.apply(rows, added)
      },
    })
  }

  // MARK: Live views over `db`

  const SORT_STEP = 10
  const idMap = rows => new Map(rows.map(r => [r.id, r]))
  const byID = (rows, id, map) => map ? map.get(id) : rows?.find(r => r.id === id)
  const nextSortOrder = rows => rows.reduce((m, r) => (typeof r.sortOrder === "number" && r.sortOrder > m ? r.sortOrder : m), 0) + SORT_STEP
  // After the last subtask or line of text on the project page.
  const endOf = parentID => nextSortOrder([...db.tasks.filter(r => r.parentID === parentID), ...db.pageLines.filter(r => parentID !== null && r.projectID === parentID)])
  const templateByGenerated = () => new Map(db.taskRecurrenceOccurrences.map(o => [o.generatedTaskID, o.templateTaskID]))

  // Rules stay in the app: it says which task a repeating one stands for and which lines are done, and
  // every tick is sent to it like `start` and `stop`. A script reads back what it ticked.
  const completions = new Map(), doneLines = new Set(state?.doneLineIDs), openTasks = new Set(state?.openTaskIDs)
  const workID = taskID => state.workTaskIDs[taskID] ?? taskID
  const workRow = row => byID(db.tasks, workID(row.id)) ?? row
  function complete(table, id, isCompleted, wasCompleted) {
    completions.delete(id) // the last one counts
    // A new row is not done until it is ticked.
    if (isCompleted || originalDB.get(table).has(id) || originalTrash.get(table).has(id)) completions.set(id, { table, id, isCompleted, wasCompleted })
  }
  const isLineDone = row => completions.get(row.id)?.isCompleted ?? doneLines.has(row.id)
  const isDone = row => [...completions.values()].findLast(c => c.table === "tasks" && workID(c.id) === workID(row.id))?.isCompleted ?? workRow(row).completedAt !== null

  function lineageRows(row, taskMap) {
    const line = [], seen = new Set()
    for (let cur = row; cur && !seen.has(cur.id); cur = cur.parentID ? byID(db.tasks, cur.parentID, taskMap) : undefined) {
      seen.add(cur.id); line.push(cur)
    }
    return line
  }
  // An archived task hides everything below it.
  const isHidden = lineage => lineage.some(r => r.archivedAt !== null)
  const pathOfRow = (row, taskMap) => lineageRows(row, taskMap).map(r => r.title).reverse().join(" / ")
  function historyPathOf(taskID, sessionID, taskMap, sessionMap, occMap) {
    if (unassigned && taskID === unassigned.id) return unassigned.title
    const t = byID(db.tasks, occMap?.get(taskID) ?? taskID, taskMap) ?? byID(db.tasks, taskID, taskMap)
    return t ? pathOfRow(t, taskMap) : (byID(db.sessions, sessionID, sessionMap)?.titleSnapshot ?? "")
  }

  function subtreeTaskIDs(rootID, rows = db.tasks) {
    const children = new Map()
    for (const r of rows) if (r.parentID) {
      const list = children.get(r.parentID); if (list) list.push(r.id); else children.set(r.parentID, [r.id])
    }
    const ids = new Set([rootID]), stack = [rootID]
    while (stack.length) for (const id of children.get(stack.pop()) ?? []) if (!ids.has(id)) { ids.add(id); stack.push(id) }
    return ids
  }

  function makeLiveListProxy(readItems, writeItems) {
    const target = [], mutating = new Set(["push", "pop", "shift", "unshift", "splice", "reverse", "sort", "fill", "copyWithin"])
    const refresh = () => { target.splice(0, target.length, ...readItems()); return target }
    const proxy = new Proxy(target, {
      get(_, prop) {
        if (typeof prop === "string" && mutating.has(prop)) {
          return (...args) => {
            const list = [...readItems()], res = list[prop](...args)
            writeItems(list); refresh()
            return res === list ? proxy : res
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
    // Of a repeating task it is that of the latest day; the app gives that day what is changed here.
    const v = {}, id = workID(row.taskID), shown = f => (isSet(row, f) ? row : db.taskQuantityGoals.find(g => g.taskID === id) ?? row)[f]
    readOnly(v, "current", () => db.taskQuantityEntries.filter(x => x.taskID === id).reduce((s, x) => s + (x.amount ?? 0), 0))
    rw(v, "targetAmount", () => shown("targetAmount"), n => { row.targetAmount = Number.isInteger(n) ? n : fail("goal.targetAmount: expected a whole number") })
    rw(v, "unitLabel", () => shown("unitLabel"), s => { row.unitLabel = text(s, "goal.unitLabel") })
    return sealView(v, "goal")
  }

  const rowByView = new WeakMap()
  function makeCheckableView(row, label) {
    const v = {}
    readOnly(v, "id", () => row.id)
    rw(v, "title", () => row.title, s => { row.title = text(s, `${label} title`) })
    rw(v, "done", () => Boolean(row.isCompleted), b => { row.isCompleted = flag(b, "done") })
    const proxy = sealView(v, label)
    rowByView.set(proxy, row)
    return proxy
  }

  const inOrder = rows => rows.sort((a, b) => (a.sortOrder - b.sortOrder) || String(a.id).localeCompare(String(b.id)))
  // The rows of a list become `items`: a view in it is its row, also one of another list, and text
  // (for the first of `fields`) or values make a new one. `place` is what puts a row in the list.
  function replaceRows(table, what, prev, items, { fields, blank, place, viewOf }) {
    if (!Array.isArray(items) || items.includes(undefined)) fail(`${what}: expected an array without gaps. push() adds at the end`)
    let next = nextSortOrder(prev)
    const rows = items.map(item => {
      const known = item && typeof item === "object" ? rowByView.get(item) : null
      if (known) {
        const moved = Object.keys(place).filter(f => known[f] !== place[f])
        for (const f of moved) known[f] = place[f]
        if (moved.length) known.sortOrder = known.sortOrder // it stays where it is put
        return known
      }
      const values = typeof item === "string" ? { [fields[0]]: item } : item
      checkFields(values, fields, what)
      const row = { id: uuid(), ...blank, ...place, sortOrder: next }, view = viewOf(row)
      next += SORT_STEP
      for (const f of fields) if (values[f] !== undefined) view[f] = values[f]
      return row
    })
    if (rows.some((r, i) => i > 0 && r.sortOrder <= rows[i - 1].sortOrder)) rows.forEach((r, i) => { r.sortOrder = (i + 1) * SORT_STEP })
    const gone = new Set([...prev, ...rows].map(r => r.id))
    db[table] = db[table].filter(r => !gone.has(r.id)).concat(rows)
  }

  const sortedChecklistRows = taskID => inOrder(db.checklistItems.filter(r => r.taskID === taskID))
  const replaceChecklist = (taskID, items) => replaceRows("checklistItems", "checklist", sortedChecklistRows(taskID), items, {
    fields: ["title", "done"], blank: { title: "", isCompleted: false }, place: { taskID }, viewOf: r => makeCheckableView(r, "checklistItem"),
  })

  function makeTaskView(row) {
    const v = {}
    readOnly(v, "id", () => row.id)
    readOnly(v, "path", () => pathOfRow(row))
    readOnly(v, "category", () => {
      const a = db.taskCategoryAssignments.find(x => x.taskID === lineageRows(row).at(-1).id)
      return a ? (byID(db.taskCategories, a.categoryID)?.title ?? null) : null
    })
    readOnly(v, "hidden", () => isHidden(lineageRows(row)))
    readOnly(v, "open", () => openTasks.has(row.id))
    readOnly(v, "isDailyOccurrence", () => db.taskRecurrenceOccurrences.some(o => o.generatedTaskID === row.id))
    readOnly(v, "children", () => Object.freeze(db.tasks.filter(t => t.parentID === row.id).map(makeTaskView)), false)
    rw(v, "title", () => row.title, s => { row.title = text(s, "title") })
    rw(v, "notes", () => row.notes ?? "", s => { row.notes = (s == null || s === "") ? null : text(s, "notes") })
    rw(v, "parentID", () => row.parentID, val => {
      const next = val ?? null
      if (next !== null && typeof next !== "string") fail("parentID: expected an ID or null")
      if (row.parentID !== next) row.sortOrder = endOf(next)
      row.parentID = next
    })
    rw(v, "categoryID",
      () => row.parentID !== null ? null : (db.taskCategoryAssignments.find(a => a.taskID === row.id)?.categoryID ?? null),
      val => {
        const next = val ?? null
        if (next !== null && typeof next !== "string") fail("categoryID: expected an ID or null")
        const existing = db.taskCategoryAssignments.find(a => a.taskID === row.id)
        if (next === null) { if (existing) db.taskCategoryAssignments = db.taskCategoryAssignments.filter(a => a.taskID !== row.id) }
        else if (existing) existing.categoryID = next
        else db.taskCategoryAssignments.push({ taskID: row.id, categoryID: next })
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
    rw(v, "completed", () => isDone(row), val => {
      complete("tasks", row.id, flag(val, "completed"), (originalDB.get("tasks").get(workID(row.id)) ?? row).completedAt !== null)
    })
    rw(v, "archived", () => row.archivedAt !== null, val => {
      row.archivedAt = flag(val, "archived") ? (row.archivedAt ?? localISO(new Date())) : null
    })
    rw(v, "goal",
      () => { const g = db.taskQuantityGoals.find(x => x.taskID === row.id); return g ? makeGoalView(g) : null },
      val => {
        if (val == null) { db.taskQuantityGoals = db.taskQuantityGoals.filter(g => g.taskID !== row.id); return }
        checkFields(val, ["targetAmount", "unitLabel"], "goal")
        const old = db.taskQuantityGoals.find(g => g.taskID === row.id), goal = old ?? track({ taskID: row.id })
        Object.assign(makeGoalView(goal), { targetAmount: val.targetAmount, unitLabel: val.unitLabel })
        if (!old) db.taskQuantityGoals.push(goal)
      }
    )
    rw(v, "daily", () => isDaily(ruleOf(row.id)), val => {
      const rule = ruleOf(row.id), next = flag(val, "daily")
      if (isDaily(rule) === next) return
      const everyDay = { cadence: "daily", interval: 1, weekdayMask: [], isEnabled: true }
      if (next && rule) Object.assign(rule, everyDay)
      else if (next) db.taskRecurrenceRules.push({ templateTaskID: row.id, ...everyDay })
      else if (originalIDByObject.has(rule)) rule.isEnabled = false
      else db.taskRecurrenceRules = db.taskRecurrenceRules.filter(r => r !== rule)
    })
    rw(v, "checklist",
      () => makeLiveListProxy(() => sortedChecklistRows(row.id).map(r => makeCheckableView(r, "checklistItem")), items => replaceChecklist(row.id, items)),
      val => replaceChecklist(row.id, val)
    )
    return sealView(v, "task")
  }

  const ruleOf = taskID => db.taskRecurrenceRules.find(r => r.templateTaskID === taskID)
  function isDaily(rule) {
    const { isEnabled, cadence, interval } = { ...schemaByName.get("taskRecurrenceRules").defaults, ...rule }
    return Boolean(rule) && isEnabled && cadence === "daily" && interval === 1
  }

  function makeCategoryView(row) {
    const v = {}
    readOnly(v, "id", () => row.id)
    rw(v, "title", () => row.title, s => { row.title = text(s, "category title") })
    return sealView(v, "category")
  }

  // A record that goes to another task leaves the others of its session, and then has a note of its own.
  const notes = new Map()
  function makeHistoryEntry(seg, sessionMap, taskMap, occMap, fromMs = null, toMs = null) {
    const v = {}
    readOnly(v, "id", () => seg.id)
    readOnly(v, "sessionID", () => seg.sessionID)
    rw(v, "taskID", () => seg.taskID, val => { seg.taskID = task(val).id })
    readOnly(v, "path", () => historyPathOf(seg.taskID, seg.sessionID, taskMap, sessionMap, occMap))
    rw(v, "startedAt", () => seg.startedAt, val => { seg.startedAt = formatDate(val, "startedAt") })
    rw(v, "endedAt", () => seg.endedAt, val => { seg.endedAt = val == null ? null : formatDate(val, "endedAt") })
    readOnly(v, "minutes", () => {
      const start = Date.parse(seg.startedAt), end = seg.endedAt ? Date.parse(seg.endedAt) : Date.now()
      return Math.round(Math.max(0, (toMs !== null ? Math.min(end, toMs) : end) - (fromMs !== null ? Math.max(start, fromMs) : start)) / 6000) / 10
    })
    readOnly(v, "source", () => seg.source)
    rw(v, "note", () => notes.has(seg.id) ? notes.get(seg.id) : byID(db.sessions, seg.sessionID, sessionMap)?.note ?? null, val => {
      const session = byID(db.sessions, seg.sessionID, sessionMap), note = (val == null || val === "") ? null : text(val, "note")
      if (!session) fail(`history entry ${seg.id}: owning session ${seg.sessionID} not found`)
      const old = originalDB.get("segments").get(seg.id), isMoved = old && old.taskID !== seg.taskID
      if (isMoved && (readFrom || readTo || db.segments.some(s => s !== seg && s.sessionID === seg.sessionID))) notes.set(seg.id, note)
      else session.note = note
    })
    return sealView(v, "history")
  }

  // MARK: Quick Start & Script Globals

  const quickStartRow = rows => rows.find(x => x.key === "QuickStartTaskIDs")
  function readQuickStart() {
    const p = quickStartRow(db.syncedPreferences)
    return Array.isArray(p?.value) ? [...p.value] : []
  }
  function writeQuickStart(refs) {
    if (!Array.isArray(refs) || refs.includes(undefined)) fail("quickStart: expected an array of tasks or IDs, without gaps")
    const origPref = quickStartRow([...originalDB.get("syncedPreferences").values()]), row = quickStartRow(db.syncedPreferences)
    const existing = new Set([...readQuickStart(), ...(Array.isArray(origPref?.value) ? origPref.value : [])])
    const cleaned = refs.map(ref => (typeof ref === "string" && existing.has(ref)) ? ref : task(ref).id)
    if (row) row.value = cleaned
    else db.syncedPreferences.push({ key: "QuickStartTaskIDs", value: cleaned })
  }
  const quickStartProxy = makeLiveListProxy(readQuickStart, writeQuickStart)

  const starts = [], stops = [], logs = []
  const currentTimers = () => {
    const open = db.segments.filter(s => s.endedAt === null)
    if (!open.length) return []
    const sessionMap = idMap(db.sessions), taskMap = idMap(db.tasks), occMap = templateByGenerated()
    return open.filter(s => sessionMap.has(s.sessionID) && (taskMap.has(s.taskID) || s.taskID === unassigned?.id))
      .sort((a, b) => (Date.parse(a.startedAt) - Date.parse(b.startedAt)) || a.id.localeCompare(b.id))
      .map(s => Object.freeze({ id: s.id, taskID: s.taskID, path: historyPathOf(s.taskID, s.sessionID, taskMap, sessionMap, occMap), startedAt: s.startedAt }))
  }

  const listed = (ms, name) => ms.slice(0, 8).map(r => `${r.id} ${name(r)}`).join("; ")
  // Looks in the rows, as a view for each of them is slow in a loop. A name ends with the title.
  function find(ref, rows, what, name, isShown = () => true) {
    if (ref && typeof ref === "object") ref = ref.id
    const wanted = String(ref ?? "").trim().toLowerCase()
    if (!wanted) fail(`${what}: expected an ID, a path or a title`)
    for (const test of [
      r => r.id.toLowerCase() === wanted, r => wanted.endsWith(r.title.toLowerCase()) && name(r).toLowerCase() === wanted,
      r => r.title.toLowerCase() === wanted, r => wanted.length >= 4 && r.id.toLowerCase().startsWith(wanted),
    ]) {
      let m = rows.filter(test)
      if (m.length > 1) { const shown = m.filter(isShown); if (shown.length) m = shown }
      if (m.length === 1) return m[0]
      if (m.length) fail(`"${ref}" matches several ${what}: ${listed(m, name)}`)
    }
    const near = rows.filter(r => name(r).toLowerCase().includes(wanted) && isShown(r))
    return fail(`"${ref}" matches no ${what}` + (near.length ? `. Similar: ${listed(near, name)}` : ""))
  }

  function task(ref) {
    const wanted = String((ref && typeof ref === "object" ? ref.id : ref) ?? "").trim().toLowerCase()
    if (unassigned && wanted && [unassigned.id, ...unassigned.names].some(x => x.toLowerCase() === wanted)) {
      const v = {}
      for (const [k, value] of [["id", unassigned.id], ["title", unassigned.title], ["path", unassigned.title]]) readOnly(v, k, () => value)
      return sealView(v, "unassigned time")
    }
    let map
    const taskMap = () => map ??= idMap(db.tasks)
    return makeTaskView(find(ref, db.tasks, "tasks", r => pathOfRow(r, taskMap()), r => !isHidden(lineageRows(r, taskMap()))))
  }
  const category = ref => makeCategoryView(find(ref, db.taskCategories, "categories", r => r.title))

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
    const row = { id: uuid(), title: text(values.title, "category title"), colorHex: null, iconName: null, includesInForecast: true, sortOrder: nextSortOrder(db.taskCategories) }
    db.taskCategories.push(row); return makeCategoryView(row)
  }
  function addInboxItem(title) {
    const row = { id: uuid(), title: text(title, "inbox item"), notes: null, isCompleted: false, sortOrder: nextSortOrder(db.inboxItems.filter(i => !i.isCompleted)), completedAt: null }
    db.inboxItems.push(row); return makeCheckableView(row, "inboxItem")
  }
  function addHistory(values) {
    checkFields(values, ["task", "from", "to", "note"], "addHistory")
    for (const k of ["task", "from", "to"]) if (values[k] == null) fail(`addHistory: ${k} is required`)
    const t = task(values.task), startedAt = formatDate(values.from, "from"), endedAt = formatDate(values.to, "to")
    const sid = uuid(), seg = { id: uuid(), sessionID: sid, taskID: t.id, startedAt, endedAt, source: "manual" }
    db.sessions.push({ id: sid, taskID: t.id, source: "manual", note: (values.note == null || values.note === "") ? null : text(values.note, "note") })
    db.segments.push(seg)
    return makeHistoryEntry(seg, null, null, templateByGenerated())
  }

  // MARK: Day pages

  const LINE_KINDS = ["text", "heading", "task"]
  const lineKind = v => LINE_KINDS.includes(v) ? v : fail(`kind: expected ${LINE_KINDS.join(", ")}`)
  const sortedDayLineRows = key => inOrder(db.pageLines.filter(r => r.dayKey === key && !r.projectID))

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
    rw(v, "done", () => isLineDone(row), val => complete("pageLines", row.id, flag(val, "done"), doneLines.has(row.id)))
    const proxy = sealView(v, "day line")
    rowByView.set(proxy, row)
    return proxy
  }

  const replaceDayLines = (key, items) => replaceRows("pageLines", "day", sortedDayLineRows(key), items, {
    fields: ["text", "kind", "task", "startsAt", "minutes", "reason", "done"], place: { dayKey: key }, viewOf: makeDayLineView,
    blank: { projectID: null, kind: "text", text: "", taskID: null, startsAt: null, minutes: null, reason: null, completedAt: null },
  })

  function day(date) {
    const key = date == null ? todayDayKey() : dayKey(date, "day")
    return makeLiveListProxy(() => sortedDayLineRows(key).map(makeDayLineView), items => replaceDayLines(key, items))
  }

  function restore(ref) {
    if (ref && typeof ref === "object") ref = ref.id
    const wanted = String(ref ?? "").trim().toLowerCase()
    if (!wanted) fail("restore: expected an ID from trash")
    if (readList.length < schemaList.length || !state.trash) fail("restore: needs the whole database. Leave out --tables, --from and --to")
    const all = schemaList.flatMap(s => trash[s.name].map(row => ({ table: s.name, row })))
    let hits = all.filter(x => x.row.id.toLowerCase() === wanted)
    if (!hits.length && wanted.length >= 4) hits = all.filter(x => x.row.id.toLowerCase().startsWith(wanted))
    if (hits.length !== 1) fail(hits.length ? `"${ref}" matches several trashed rows: ${hits.slice(0, 8).map(h => `${h.table} ${h.row.id}`).join("; ")}` : `"${ref}" matches nothing in trash`)
    const { table: rootTable, row: root } = hits[0]
    const sameDel = r => r.deletedAt === root.deletedAt // what is deleted at once has the same time
    const restored = new Map(schemaList.map(s => [s.name, new Set()]))
    const live = new Map(schemaList.map(s => [s.name, new Set(db[s.name].map(r => r.id))]))
    const uniq = new Map(schemaList.map(s => [s.name, new Set(s.uniqueFields.length ? db[s.name].map(r => s.uniqueFields.map(f => r[f]).join("|")) : [])]))
    const bring = (tbl, row) => {
      const s = schemaByName.get(tbl), key = s.uniqueFields.length ? s.uniqueFields.map(f => row[f]).join("|") : null
      if (live.get(tbl).has(row.id) || (key && uniq.get(tbl).has(key))) return false
      db[tbl].push(row); live.get(tbl).add(row.id); restored.get(tbl).add(row.id); if (key) uniq.get(tbl).add(key)
      restoredRows.add(row); trashRows.set(tbl, Object.freeze(trash[tbl].filter(x => x !== row))); return true
    }
    bring(rootTable, root)
    if (rootTable === "segments" && !live.get("sessions").has(root.sessionID)) {
      const s = trash.sessions.find(x => x.id === root.sessionID && sameDel(x)); if (s) bring("sessions", s)
    }
    if (rootTable === "taskQuantityGoals") { // that of the latest day went with it
      const g = trash.taskQuantityGoals.find(x => x.taskID === workID(root.taskID) && sameDel(x)); if (g) bring("taskQuantityGoals", g)
    }
    for (let grew = true; grew;) {
      grew = false
      for (const s of schemaList) {
        for (const row of [...trash[s.name]]) {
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
    const taskID = task(ref).id
    if (!alongside) starts.length = 0
    if (!starts.some(s => s.taskID === taskID)) starts.push({ taskID, alongside })
  }
  // A repeating task runs as the task of one of its days.
  function isTimerOf(id) {
    const ids = new Set([id, ...db.taskRecurrenceOccurrences.filter(o => o.templateTaskID === id).map(o => o.generatedTaskID)])
    return t => ids.has(t.taskID)
  }
  function stop(ref, note) {
    const { id, path } = task(ref), running = currentTimers().filter(isTimerOf(id))
    if (!running.length) fail(`No timer is running for "${path}"`)
    const stopNote = note == null ? null : text(note, "note")
    for (const t of running) stops.push({ segmentID: t.id, note: stopNote })
  }
  const stopAll = () => { for (const t of currentTimers()) stops.push({ segmentID: t.id, note: null }) }

  // Records keep the id of a deleted task, so it still finds them.
  function deletedTaskIDs(ref) {
    const wanted = String((ref && typeof ref === "object" ? ref.id : ref) ?? "").trim().toLowerCase()
    if (!/^[0-9a-f]{8}[0-9a-f-]*$/.test(wanted)) return null
    const gone = state.trash?.tasks ? trash.tasks : [], live = new Set([unassigned?.id, ...db.tasks.map(r => r.id)])
    const ids = [...new Set([...gone.map(r => r.id), ...db.segments.map(s => s.taskID)])].filter(id => id.toLowerCase().startsWith(wanted))
    return ids.length === 1 && !live.has(ids[0]) ? subtreeTaskIDs(ids[0], [...db.tasks, ...gone]) : null
  }

  function history(options = {}) {
    checkFields(options, ["from", "to", "task"], "history")
    const fromMs = options.from != null ? parseDate(options.from, "from", "start").getTime() : null
    const toMs = options.to != null ? parseDate(options.to, "to", "end").getTime() : null
    if (fromMs !== null && toMs !== null && fromMs >= toMs) fail(`history: "from" (${options.from}) must be before "to" (${options.to})`)
    if ((readFrom && !(fromMs >= Date.parse(readFrom))) || (readTo && !(toMs !== null && toMs <= Date.parse(readTo)))) {
      fail(`history: only ${readFrom ?? "the beginning"} to ${readTo ?? "now"} was read. Ask for a time in it, or change --from and --to`)
    }
    const allowed = options.task != null ? deletedTaskIDs(options.task) ?? subtreeTaskIDs(task(options.task).id) : null
    const nowMs = Date.now(), matched = []
    for (const s of db.segments) {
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
  readOnly(globalThis, "tasks", () => Object.freeze(db.tasks.map(makeTaskView)), true, true)
  readOnly(globalThis, "categories", () => Object.freeze(db.taskCategories.map(makeCategoryView)), true, true)
  readOnly(globalThis, "timers", () => Object.freeze(currentTimers()), true, true)
  readOnly(globalThis, "inbox", () => Object.freeze(
    db.inboxItems.filter(i => !i.isCompleted).sort((a, b) => (a.sortOrder - b.sortOrder) || a.id.localeCompare(b.id)).map(r => makeCheckableView(r, "inboxItem"))
  ), true, true)
  rw(globalThis, "quickStart", () => quickStartProxy, writeQuickStart, true)

  const log = (...vals) => { logs.push(vals.map(v => typeof v === "string" ? v : JSON.stringify(v) ?? String(v)).join(" ")) }
  const globals = { task, category, addTask, addCategory, start, stop, stopAll, addInboxItem, history, addHistory, day, restore, console: { log } }
  for (const name in globals) readOnly(globalThis, name, () => globals[name], true, true)

  // MARK: Diffing `finish()`

  // Sends every value that is not as it was; the app says which columns there are and may be written.
  function finish() {
    const changes = [], nowISO = localISO(new Date())
    for (const s of readList) {
      const table = s.name, rows = db[table]
      if (!Array.isArray(rows)) fail(`db.${table}: expected an array`)
      const known = new Set(s.fields), roSet = new Set([...s.readOnlyFields, "deletedAt"]), dateSet = new Set([...s.dateFields, "deletedAt"])
      const writable = s.fields.filter(f => !roSet.has(f))
      const origMap = originalDB.get(table), trashMap = originalTrash.get(table), seen = new Set(), keyOf = r => s.uniqueFields.length ? s.uniqueFields.map(f => r[f]).join("|") : r.id
      const hasCompletion = table === "inboxItems" || table === "checklistItems"
      const norm = (id, f, raw) => dateSet.has(f) ? formatDate(raw, `${table} (${id}).${f}`, f === "dueAt" ? "due" : null) : copy(raw)
      const sameField = (f, a, b) => dateSet.has(f) ? sameDate(a, b) : same(a, b)

      for (let i = 0; i < rows.length; i++) {
        const row = rows[i]
        if (!row || typeof row !== "object" || Array.isArray(row)) fail(`${table}[${i}]: expected an object`)
        const tracked = originalIDByObject.get(row)
        if (tracked && (tracked.table !== table || row.id !== tracked.id)) fail(`${tracked.table} (${tracked.id}): a row keeps its table and its id`)
        if (row.id == null) row.id = assignID(table, row)
        else if (typeof row.id !== "string" || !row.id.trim()) fail(`${table}[${i}].id: expected a non-empty string`)
        const id = row.id
        if (seen.has(id.toUpperCase()) || seen.has(keyOf(row))) fail(`${table} (${id}): there already is a row with ${s.uniqueFields.length ? `this ${s.uniqueFields.join(" and ")}` : "this id"}. Edit that one, or take it out first`)
        seen.add(id.toUpperCase()); seen.add(keyOf(row))
        const orig = origMap.get(id), trashed = orig ? null : trashMap.get(id), before = {}, after = {}
        const compare = f => {
          // A new row in the place of one with the same key starts from the defaults.
          const raw = row[f] === undefined && orig && !tracked ? (roSet.has(f) ? orig[f] : s.defaults[f]) : row[f]
          const isGiven = isSet(row, f) && !roSet.has(f)
          if (f === "id" || (orig ? raw === orig[f] && !isGiven && (raw === null || typeof raw !== "object") : raw === undefined)) return
          const value = norm(id, f, raw ?? null), was = orig ? orig[f] ?? null : trashed && roSet.has(f) ? trashed[f] : undefined
          if (was !== undefined && !isGiven && sameField(f, was, value)) return
          if (orig) before[f] = was
          after[f] = value
        }
        for (const f of s.fields) compare(f)
        for (const f in row) if (!known.has(f)) compare(f)
        if (hasCompletion) { // one follows from the other
          const old = orig ?? trashed, isNew = f => Object.hasOwn(after, f) && (old ? !sameField(f, old[f], after[f]) : Boolean(after[f]))
          // A new row, often a copy, does not ask for null, and one from the trash only for what is new.
          const isAsked = f => Object.hasOwn(after, f) && (orig || (trashed ? isNew(f) : f === "isCompleted" || after[f] !== null))
          if (isAsked("isCompleted") && isAsked("completedAt") && after.isCompleted !== (after.completedAt !== null)) {
            fail(`${table} (${id}): isCompleted and completedAt contradict each other. Give one, and the other follows`)
          }
          if (isNew("isCompleted") !== isNew("completedAt")) {
            const f = isNew("isCompleted") ? "completedAt" : "isCompleted"
            const value = f === "isCompleted" ? after.completedAt !== null : after.isCompleted ? nowISO : null
            if (!orig || !sameField(f, orig[f], value)) { if (orig) before[f] = orig[f]; after[f] = value }
          }
        }
        if (!orig || Object.keys(after).length) changes.push({ table, id, before: orig ? before : null, after })
      }
      const kept = new Map(rows.map(r => [r.id.toUpperCase(), r]))
      for (const row of rowsRead.get(table)) {
        const id = row.id, orig = origMap.get(id), before = {}, copied = kept.get(id.toUpperCase())
        if (copied === row) continue
        const changed = writable.find(f => !sameField(f, orig[f] ?? null, row[f] ?? null) && !(copied && sameField(f, copied[f] ?? null, row[f])))
        if (changed) fail(`${table} (${id}): ${changed} was changed ${copied ? "in the old row, but a copy has taken its place. Change the copy" : "and the row was taken out. Do one of the two"}`)
        if (copied) continue
        for (const f of writable) before[f] = orig[f]
        changes.push({ table, id, before, after: null })
      }
    }

    const stopMap = new Map()
    for (const s of stops) stopMap.set(s.segmentID, { segmentID: s.segmentID, note: s.note ?? stopMap.get(s.segmentID)?.note ?? null })
    // What a script ticks and takes out was ticked first.
    const ticks = [...completions.values()].filter(c => originalDB.get(c.table).has(c.id) || db[c.table].some(r => r.id === c.id))
    // Other rows go with a deleted one. The app checks that this script knew them.
    const known = changes.some(c => !c.after)
      ? { from: readFrom, to: readTo, versions: Object.fromEntries(readList.map(s => [s.name, Object.fromEntries([...originalDB.get(s.name)].map(([id, r]) => [id, r.updatedAt]))])) }
      : undefined
    return [JSON.stringify({ changes, known, completions: ticks, notes: [...notes].filter(([id]) => db.segments.some(s => s.id === id)).map(([segmentID, note]) => ({ segmentID, note })), stops: [...stopMap.values()], starts }), JSON.stringify(logs)]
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
  function details(row, items) {
    const f = []
    if (isDone(row)) f.push("completed")
    if (row.archivedAt !== null) f.push("archived")
    if (row.dueAt) f.push(`due ${localDT(row.dueAt)}`)
    if (row.estimatedSeconds) f.push(`${Math.round(row.estimatedSeconds / 60)}m`)
    if (items.length) f.push(`${items.filter(i => i.isCompleted).length}/${items.length}`)
    return f.length ? `  (${f.join(", ")})` : ""
  }
  const summary = e => line(e) + details(byID(db.tasks, e.id), sortedChecklistRows(e.id))

  const DETAILS = ["tasks", "checklistItems", "taskCategories", "taskCategoryAssignments"]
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
      const assignByTask = new Map(db.taskCategoryAssignments.map(a => [a.taskID, a.categoryID]))
      const itemsByTask = Map.groupBy(db.checklistItems, i => i.taskID)
      return db.tasks.flatMap(r => {
        const lin = lineageRows(r, taskMap), path = lin.map(x => x.title).reverse().join(" / ")
        if (isHidden(lin) !== Boolean(opt.archived)) return []
        if ((wanted && (catMap.get(assignByTask.get(lin.at(-1).id))?.title ?? null) !== wanted) || !path.toLowerCase().includes(q)) return []
        return [`${r.id.slice(0, 8)}  ${path}${details(r, itemsByTask.get(r.id) ?? [])}`]
      }).join("\n") || "No tasks"
    }, DETAILS],
    show: [[], words => {
      const e = task(words.join(" "))
      return [
        summary(e), e.category && `Category: ${e.category}`, state.schedules[e.id] && `Repeats: ${state.schedules[e.id]}`,
        e.goal && `Goal: ${e.goal.current}/${e.goal.targetAmount} ${e.goal.unitLabel}`, e.notes && `\n${e.notes}\n`,
        ...e.checklist.map((i, idx) => `${idx + 1}. [${i.done ? "x" : " "}] ${i.title}`),
      ].filter(Boolean).join("\n")
    }, [...DETAILS, "taskQuantityGoals", "taskQuantityEntries"]],
    add: [Object.keys(editors), (words, opt) => {
      const e = addTask({ title: words.join(" ") }); for (const k in opt) editors[k](e, opt[k]); return summary(e)
    }, [...DETAILS, "pageLines"]],
    set: [Object.keys(editors), (words, opt) => {
      const e = task(words.join(" "))
      if (!Object.keys(opt).length) fail("Nothing to change. See tt help")
      for (const k in opt) editors[k](e, opt[k]); return summary(e)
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
    }, ["tasks", "checklistItems"]],
    archive: [[], words => { const e = task(words.join(" ")); e.archived = true; return `Archived  ${line(e)}` }, ["tasks"]],
    restore: [[], words => { const e = task(words.join(" ")); e.archived = false; return `Restored  ${line(e)}` }, ["tasks"]],
    start: [["alongside"], (words, opt) => {
      const e = task(words.join(" ")), alongside = Boolean(opt.alongside)
      start(e, { alongside })
      const own = isTimerOf(e.id), others = currentTimers().filter(t => !own(t))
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
    const from = ["status", "start", "stop"].includes(name) ? localISO(new Date()) : formatDate(query.from, "from", "start"), to = formatDate(query.to, "to", "end")
    if (from && to && Date.parse(from) >= Date.parse(to)) fail(`${name}: --from ${query.from} is not before --to ${query.to}`)
    return JSON.stringify({
      rest,
      read: isWhole ? undefined : { tables: listed?.filter(t => t !== "trash"), trash: Boolean(listed?.includes("trash")), from, to },
    })
  }

  return {
    usage, finish, reads,
    hasCommand: name => Object.hasOwn(commands, name),
    command(name, words) { const [allowed, run] = commands[name], { rest, options } = parse(words, name, allowed); return run(rest, options) },
    output: v => JSON.stringify(copy(v)),
  }
})
