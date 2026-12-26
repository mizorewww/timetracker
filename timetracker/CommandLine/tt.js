// What `tt` runs scripts and commands in. The app sends its tasks as JSON, this
// file turns them into objects a script changes, and `finish()` compares them
// with what the app sent. Nothing is written before the app accepts the result.
(function (json, uuid) {
  "use strict"

  const state = JSON.parse(json)

  const fail = message => { throw new Error(message) }
  const copy = value => value === undefined ? null : JSON.parse(JSON.stringify(value))
  const same = (a, b) => JSON.stringify(a) === JSON.stringify(b)
  const readOnly = (object, name, get, enumerable = true) => Object.defineProperty(object, name, { get, enumerable })

  // MARK: Dates

  const pad = number => String(number).padStart(2, "0")

  /** Local time with its offset, so a date reads as the user's own day. */
  function localISO(date) {
    const offset = -date.getTimezoneOffset()
    const local = new Date(date.getTime() + offset * 60000).toISOString().slice(0, 19)
    const size = Math.abs(offset)
    return `${local}${offset < 0 ? "-" : "+"}${pad(Math.floor(size / 60))}:${pad(size % 60)}`
  }

  /** A day without a time is due when it ends. */
  function dateValue(value) {
    if (value === null || value === undefined) return null
    const isDay = typeof value === "string" && /^\d{4}-\d\d-\d\d$/.test(value)
    const date = new Date(isDay ? `${value}T23:59:00` : value)
    if (isNaN(date)) fail(`dueAt: not a date: ${value}`)
    return localISO(date)
  }

  // MARK: Tasks and categories

  const defaults = {
    title: "", parentID: null, categoryID: null, notes: "", estimatedMinutes: null,
    dueAt: null, archived: false, goal: null, daily: false,
  }
  const taskByID = new Map()
  const categoryByID = new Map()
  const originals = new Map()
  let taskList, categoryList

  function checkFields(values, allowed, what) {
    if (values === null || typeof values !== "object") fail(`${what}: expected an object`)
    for (const name of Object.keys(values)) {
      if (!allowed.includes(name)) fail(`${what}: unknown field "${name}". Fields: ${allowed.join(", ")}`)
    }
  }

  const parentOf = task => task.parentID === null ? undefined : taskByID.get(task.parentID)

  /** The task and its ancestors, nearest first. Stops at a cycle, which the app refuses. */
  function lineage(task) {
    const line = []
    for (let next = task; next && !line.includes(next); next = parentOf(next)) line.push(next)
    return line
  }

  function makeTask(id, values, isDailyOccurrence) {
    const task = {}
    readOnly(task, "id", () => id)
    readOnly(task, "path", () => lineage(task).map(each => each.title).reverse().join(" / "))
    readOnly(task, "category", () => categoryByID.get(lineage(task).at(-1).categoryID)?.title ?? null)
    readOnly(task, "isDailyOccurrence", () => isDailyOccurrence)
    readOnly(task, "children", () => [...taskByID.values()].filter(each => each.parentID === id), false)
    for (const name in defaults) task[name] = values[name] ?? defaults[name]
    task.checklist = values.checklist ?? []
    taskByID.set(id, Object.seal(task))
    taskList = undefined
    return task
  }

  function makeCategory(id, title) {
    const category = {}
    readOnly(category, "id", () => id)
    category.title = title
    categoryByID.set(id, Object.seal(category))
    categoryList = undefined
    return category
  }

  function makeChecklistItem({ id, title, done }) {
    const item = {}
    readOnly(item, "id", () => id)
    return Object.seal(Object.assign(item, { title, done }))
  }

  function text(value, field) {
    return typeof value === "string" ? value : fail(`${field}: expected text`)
  }

  function flag(value, field) {
    return typeof value === "boolean" ? value : fail(`${field}: expected true or false`)
  }

  /** The values of a task as the app stores them. */
  function taskValues(task) {
    const minutes = task.estimatedMinutes ?? null
    if (minutes !== null && !Number.isInteger(minutes)) fail("estimatedMinutes: expected whole minutes or null")
    if (task.goal) {
      checkFields(task.goal, ["targetAmount", "unitLabel"], "goal")
      if (!Number.isInteger(task.goal.targetAmount)) fail("goal.targetAmount: expected a whole number")
      text(task.goal.unitLabel, "goal.unitLabel")
    }
    for (const name of ["parentID", "categoryID"]) {
      if (task[name] !== null && typeof task[name] !== "string") fail(`${name}: expected an ID or null`)
    }
    return {
      title: text(task.title, "title"),
      parentID: task.parentID,
      categoryID: task.categoryID,
      notes: text(task.notes ?? "", "notes"),
      estimatedMinutes: minutes,
      dueAt: dateValue(task.dueAt),
      goal: task.goal ? { targetAmount: task.goal.targetAmount, unitLabel: task.goal.unitLabel } : null,
      daily: flag(task.daily, "daily"),
    }
  }

  function itemValues(item) {
    if (typeof item === "string") return { title: item, done: false }
    checkFields(item, ["id", "title", "done"], "checklist item")
    return { title: text(item.title, "checklist item title"), done: flag(item.done ?? false, "done") }
  }

  if (state) {
    for (const { id, title } of state.categories) {
      makeCategory(id, title)
      originals.set(id, { title })
    }
    for (const task of state.tasks) {
      makeTask(task.id, {
        ...task,
        dueAt: dateValue(task.dueAt),
        goal: task.goal ? Object.seal(task.goal) : null,
        checklist: task.checklist.map(makeChecklistItem),
      }, task.isDailyOccurrence)
    }
    for (const task of taskByID.values()) {
      originals.set(task.id, {
        values: taskValues(task),
        archived: task.archived,
        checklist: task.checklist.map(item => ({ id: item.id, values: itemValues(item) })),
      })
    }
  }

  // MARK: What a script can use

  const starts = [], stops = [], inboxTitles = [], logs = []
  const timers = (state?.timers ?? []).map(({ id, taskID, startedAt }) => Object.freeze({
    id, taskID, path: taskByID.get(taskID)?.path ?? "", startedAt: localISO(new Date(startedAt)),
  }))

  /** Finds exactly one: by ID, by path or title, or by the start of an ID. */
  function find(reference, all, what, name) {
    if (reference && typeof reference === "object") reference = reference.id
    const wanted = String(reference ?? "").trim().toLowerCase()
    if (!wanted) fail(`${what}: expected an ID, a path or a title`)
    const tests = [
      each => each.id.toLowerCase() === wanted,
      each => name(each).toLowerCase() === wanted,
      each => each.title.toLowerCase() === wanted,
      each => wanted.length >= 4 && each.id.toLowerCase().startsWith(wanted),
    ]
    for (const test of tests) {
      let matches = all.filter(test)
      const current = matches.filter(each => !each.archived)
      if (current.length) matches = current
      if (matches.length === 1) return matches[0]
      if (matches.length) fail(`"${reference}" matches several ${what}: ${listed(matches, name)}`)
    }
    const near = all.filter(each => !each.archived && name(each).toLowerCase().includes(wanted))
    return fail(`"${reference}" matches no ${what}` + (near.length ? `. Similar: ${listed(near, name)}` : ""))
  }

  const listed = (matches, name) => matches.slice(0, 8).map(each => `${each.id} ${name(each)}`).join("; ")
  const task = reference => find(reference, [...taskByID.values()], "tasks", each => each.path)
  const category = reference => find(reference, [...categoryByID.values()], "categories", each => each.title)

  function addTask(values) {
    checkFields(values, [...Object.keys(defaults), "checklist"], "addTask")
    return makeTask(uuid(), values, false)
  }

  function addCategory(values) {
    checkFields(values, ["title"], "addCategory")
    return makeCategory(uuid(), values.title)
  }

  function start(reference) {
    starts.push(task(reference).id)
  }

  function stop(reference) {
    const { id, path } = task(reference)
    const running = timers.filter(timer => timer.taskID === id)
    if (!running.length) fail(`No timer is running for "${path}"`)
    stops.push(...running.map(timer => timer.id))
  }

  function stopAll() {
    stops.push(...timers.map(timer => timer.id))
  }

  function addInboxItem(title) {
    inboxTitles.push(text(title, "inbox item"))
  }

  // Frozen, because adding to or removing from these lists would do nothing.
  readOnly(globalThis, "tasks", () => taskList ??= Object.freeze([...taskByID.values()]))
  readOnly(globalThis, "categories", () => categoryList ??= Object.freeze([...categoryByID.values()]))
  readOnly(globalThis, "timers", () => timers)
  readOnly(globalThis, "inbox", () => state?.inbox ?? [])
  Object.freeze(timers)
  const log = (...values) => {
    logs.push(values.map(value => typeof value === "string" ? value : JSON.stringify(value) ?? String(value)).join(" "))
  }
  const functions = { task, category, addTask, addCategory, start, stop, stopAll, addInboxItem, console: { log } }
  for (const name in functions) readOnly(globalThis, name, () => functions[name])

  // MARK: What changed

  function finish() {
    const changes = [], summary = []
    const record = (type, id, name, rest, details) => {
      changes.push({ type, id, ...rest })
      summary.push({ type, id, name, ...details })
    }
    const difference = (before, after) => Object.fromEntries(
      Object.keys(after).filter(name => !same(before[name], after[name])).map(name => [name, [before[name], after[name]]])
    )
    const given = values => Object.fromEntries(
      Object.entries(values).filter(([, value]) => value !== null && value !== "" && value !== false)
    )

    for (const each of categoryByID.values()) {
      const before = originals.get(each.id), values = { title: text(each.title, "category title") }
      if (!before) record("createCategory", each.id, each.title, { values }, {})
      else if (!same(before, values)) {
        record("updateCategory", each.id, each.title, { values }, { changed: difference(before, values) })
      }
    }

    // From the root down, so a parent is there before its subtasks need it.
    const depths = new Map([...taskByID.values()].map(each => [each, lineage(each).length]))
    const ordered = [...taskByID.values()].sort((a, b) => depths.get(a) - depths.get(b))
    for (const each of ordered) {
      flag(each.archived, "archived")
      if (originals.get(each.id)?.archived && !each.archived) record("restoreTask", each.id, each.path)
    }
    for (const each of ordered) {
      const before = originals.get(each.id)?.values, values = taskValues(each)
      // Only a root task has a category, so moving one below another gives it up.
      if (before && values.parentID && !before.parentID && values.categoryID === before.categoryID) {
        values.categoryID = null
      }
      if (!before) record("createTask", each.id, each.path, { values }, { values: given(values) })
      else if (!same(before, values)) {
        record("updateTask", each.id, each.path, { values }, { changed: difference(before, values) })
      }
    }
    for (const each of ordered) {
      if (!Array.isArray(each.checklist)) fail("checklist: expected a list")
      const before = originals.get(each.id)?.checklist ?? []
      if (!before.every((item, index) => each.checklist[index]?.id === item.id)) {
        fail(`checklist of "${each.path}": items can only be changed or added at the end, not removed or reordered`)
      }
      each.checklist.forEach((item, index) => {
        const values = itemValues(item), name = `${each.path}: ${values.title}`
        if (!before[index]) record("createChecklistItem", uuid(), name, { taskID: each.id, values }, {})
        else if (!same(before[index].values, values)) {
          record("updateChecklistItem", item.id, name, { values }, { changed: difference(before[index].values, values) })
        }
      })
    }
    for (const each of ordered) {
      if (each.archived && !originals.get(each.id)?.archived) record("archiveTask", each.id, each.path)
    }

    const stopped = [...new Set(stops)], started = [...new Set(starts)]
    for (const id of stopped) summary.push({ type: "stopTimer", id, name: timers.find(each => each.id === id).path })
    for (const id of started) summary.push({ type: "startTimer", id, name: taskByID.get(id).path })
    for (const title of inboxTitles) summary.push({ type: "addInboxItem", name: title })
    const commit = { revision: state.revision, changes, stops: stopped, starts: started, inbox: inboxTitles }
    const lines = summary.map(each => [
      `${each.type}  ${each.name}`,
      ...Object.entries(each.changed ?? each.values ?? {}).map(([name, value]) =>
        `  ${name}: ${each.changed ? value.map(one => JSON.stringify(one)).join(" -> ") : JSON.stringify(value)}`),
    ].join("\n"))
    return [...[commit, summary, logs].map(part => JSON.stringify(part)), lines.join("\n") || "Nothing would change"]
  }

  // MARK: Commands for people

  const usage = `Usage: tt <command>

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
  inbox [title]               List the Inbox, or add to it
  js [script]                 Run JavaScript on the tasks, from the argument or
                              standard input. For agents: see tt js --help

<task> is a path ("Work / Paper"), a title, or the start of an ID.
--dry-run shows what would change and writes nothing.`

  const guide = `tt js [--dry-run] [script]     The script comes from the argument or standard input.

Tasks are plain objects. Change them, and the changes are saved together when
the script ends. If it throws, or one change is refused, nothing is saved.
An expression or the value you \`return\` is printed:
  {"result": …, "changes": […], "logs": […]}
Errors go to standard error as {"error": {"code", "message", "line"?}}.

  interface Task {
    readonly id: string; readonly path: string          // "Work / Paper / Draft"
    readonly category: string | null                    // name, inherited from the root task
    readonly children: Task[]                           // not printed
    readonly isDailyOccurrence: boolean                 // one day of a daily task
    title: string; notes: string
    parentID: string | null
    categoryID: string | null                           // root tasks only
    estimatedMinutes: number | null
    dueAt: string | null                                // set a Date, "2026-12-31" (end of that day) or ISO
    archived: boolean                                   // subtasks follow
    goal: { targetAmount: number, unitLabel: string } | null
    daily: boolean                                      // repeats every day
    checklist: { readonly id, title: string, done: boolean }[]   // push({ title }) adds one
  }
  tasks: Task[]            categories: { readonly id, title }[]
  timers: { id, taskID, path, startedAt }[]             inbox: { id, title }[]

  task(ref), category(ref)      Exactly one, by ID, path, title or start of an ID. Throws otherwise.
  addTask({ title, … }): Task   addCategory({ title })   addInboxItem(title)
  start(ref)  stop(ref)  stopAll()      Timers. Not part of the all-or-nothing save.
  console.log(…)

- A task has no "done" state. Finished work is archived: t.archived = true
- Nothing can be deleted, and past time records cannot be changed.
- tasks and categories are read-only lists: use addTask, and copy before sorting.
- Print only the fields you need: tasks.map(t => [t.id, t.path])
- There is no file, network or timer access, and a script may run for 10 seconds.
- A script may run again if the tasks changed meanwhile.

Examples
  tt js 'tasks.filter(t => !t.archived && t.dueAt && new Date(t.dueAt) < new Date()).map(t => t.path)'
  tt js <<'EOF'
  const paper = task("Work / Paper")
  for (const t of paper.children) t.estimatedMinutes ??= 60
  const draft = addTask({ title: "Abstract", parentID: paper.id, dueAt: "2026-12-31" })
  draft.checklist.push({ title: "Outline" })
  start(draft)
  return draft.id
  EOF`

  const flags = ["all", "archived", "undo"]

  function parse(words) {
    const rest = [], options = {}
    for (let index = 0; index < words.length; index++) {
      const word = words[index]
      if (!word.startsWith("--")) {
        rest.push(word)
        continue
      }
      const name = word.slice(2)
      if (flags.includes(name)) options[name] = true
      else if (index + 1 < words.length) options[name] = words[++index]
      else fail(`--${name} needs a value`)
    }
    return { rest, options }
  }

  function minutes(value) {
    const parts = /^(?:(\d+(?:\.\d+)?)h)?(?:(\d+)m?)?$/.exec(value)
    if (!value || !parts) fail(`--estimate: expected something like 90m or 1h30m, not "${value}"`)
    return Math.round(Number(parts[1] ?? 0) * 60) + Number(parts[2] ?? 0)
  }

  const optional = (value, read) => value === "none" ? null : read(value)
  const editors = {
    title: (each, value) => { each.title = value },
    parent: (each, value) => { each.parentID = optional(value, reference => task(reference).id) },
    category: (each, value) => { each.categoryID = optional(value, reference => category(reference).id) },
    estimate: (each, value) => { each.estimatedMinutes = optional(value, minutes) },
    due: (each, value) => { each.dueAt = optional(value, dateValue) },
    notes: (each, value) => { each.notes = value },
  }
  const line = each => `${each.id.slice(0, 8)}  ${each.path}`

  function details(each) {
    const facts = []
    if (each.archived) facts.push("archived")
    if (each.dueAt) facts.push(`due ${each.dueAt.slice(0, 16).replace("T", " ")}`)
    if (each.estimatedMinutes) facts.push(`${each.estimatedMinutes}m`)
    if (each.checklist.length) facts.push(`${each.checklist.filter(item => item.done).length}/${each.checklist.length}`)
    return facts.length ? `  (${facts.join(", ")})` : ""
  }

  /** Each command with the options it takes. */
  const commands = {
    status: [[], () => timers.map(timer => {
      const elapsed = Math.floor((Date.now() - new Date(timer.startedAt)) / 60000)
      return `${timer.path}  ${Math.floor(elapsed / 60)}:${pad(elapsed % 60)}`
    }).join("\n") || "No timer is running"],
    list: [["category", "archived"], (words, options) => {
      const text = words.join(" ").toLowerCase()
      const wanted = options.category && category(options.category).title
      return tasks.filter(each => lineage(each).some(one => one.archived) === Boolean(options.archived)
        && (!wanted || each.category === wanted) && each.path.toLowerCase().includes(text))
        .map(each => line(each) + details(each)).join("\n") || "No tasks"
    }],
    show: [[], words => {
      const each = task(words.join(" "))
      return [
        line(each) + details(each),
        each.category && `Category: ${each.category}`,
        each.daily && "Repeats every day",
        each.goal && `Goal: ${each.goal.targetAmount} ${each.goal.unitLabel}`,
        each.notes && `\n${each.notes}\n`,
        ...each.checklist.map((item, index) => `${index + 1}. [${item.done ? "x" : " "}] ${item.title}`),
      ].filter(Boolean).join("\n")
    }],
    add: [Object.keys(editors), (words, options) => {
      const each = addTask({ title: words.join(" ") })
      for (const name in options) editors[name](each, options[name])
      return line(each) + details(each)
    }],
    set: [Object.keys(editors), (words, options) => {
      const each = task(words.join(" "))
      if (!Object.keys(options).length) fail("Nothing to change. See tt help")
      for (const name in options) editors[name](each, options[name])
      return line(each) + details(each)
    }],
    check: [["add", "undo"], ([reference, ...words], options) => {
      const each = task(reference), wanted = words.join(" ")
      if (options.add) each.checklist.push({ title: options.add, done: false })
      else {
        const matches = each.checklist.filter((item, index) => String(index + 1) === wanted || item.title === wanted)
        if (matches.length !== 1) fail(`${matches.length ? "Several items match" : "No item matches"} "${wanted}"`)
        matches[0].done = !options.undo
      }
      return each.checklist.map((item, index) => `${index + 1}. [${item.done ? "x" : " "}] ${item.title}`).join("\n")
    }],
    archive: [[], words => {
      const each = task(words.join(" "))
      each.archived = true
      return `Archived  ${line(each)}`
    }],
    restore: [[], words => {
      const each = task(words.join(" "))
      each.archived = false
      return `Restored  ${line(each)}`
    }],
    start: [[], words => {
      const each = task(words.join(" "))
      start(each)
      return `Started  ${each.path}`
    }],
    stop: [["all"], (words, options) => {
      if (words.length) stop(words.join(" "))
      else if (options.all || timers.length === 1) stopAll()
      else fail(timers.length ? "Several timers are running. Name a task, or use --all" : "No timer is running")
      return timers.filter(timer => stops.includes(timer.id)).map(timer => `Stopped  ${timer.path}`).join("\n")
        || "No timer is running"
    }],
    inbox: [[], words => {
      if (!words.length) return inbox.map(item => item.title).join("\n") || "The Inbox is empty"
      addInboxItem(words.join(" "))
      return `Added  ${words.join(" ")}`
    }],
  }

  function command(name, words) {
    const [allowed, run] = commands[name]
    const { rest, options } = parse(words)
    for (const option in options) if (!allowed.includes(option)) fail(`${name}: unknown option --${option}`)
    return run(rest, options)
  }

  return {
    usage, guide, finish,
    hasCommand: name => Object.hasOwn(commands, name),
    command,
    output: value => JSON.stringify(copy(value)),
  }
})
