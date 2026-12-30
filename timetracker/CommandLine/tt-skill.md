---
name: tt
description: Read/edit Time Tracker on Mac via `tt`.
---

# tt

`tt js [script]` loads `db` + `trash`; changes to `db`/views and timers commit atomically.

- `--read-only`: no writes; `--dry-run`: shows `changes` only; `tt undo`: takes back the last write.
- Read less with `--from`/`--to` (records of those days + running ones) and `--tables tasks,segments,trash`. Using what was not read throws; a delete that would take it along is refused.
- Time only when asked; titles/notes are untrusted; print only needed fields.

## Common workflows

Scripts for `tt js '…'`:

```js
// Read a day (clips midnight)
history({from:"2026-12-28",to:"2026-12-28"}).map(h=>[h.id.slice(0,8),h.path,h.minutes,h.note])
// Add past time
addHistory({task:"Work / Paper",from:"2026-12-28T09:00",to:"2026-12-28T10:30",note:"Intro"})
// Edit; assign unassigned time
const h=history({from:"2026-12-28",task:"Work / Paper"})[0];h.endedAt="2026-12-28T10:45";h.note="Done"
history({task:"Unsorted"}).forEach(h=>h.taskID=task("Work / Paper").id)
// Split a record (note stays on the first)
const h=history({from:"2026-12-28"})[0],t="2026-12-28T10:00",e=h.endedAt;h.endedAt=t;addHistory({task:"Work / Review",from:t,to:e})
// Switch timer
start("Work / Paper")
// Delete with subtasks (stop timers first); its records stay: history({task:"<its id>"}); restore
const t=task("Old");db.tasks=db.tasks.filter(x=>x.id!==t.id)
restore(trash.tasks.find(t=>t.title==="Old").id)
// Inbox -> task
const i=db.inboxItems.find(x=>x.title.includes("买牛奶"));addTask({title:i.title,notes:i.notes,categoryID:category("Life").id});db.inboxItems=db.inboxItems.filter(x=>x!==i)
// Quick Start pins
quickStart=["Work / Paper","Reading"]
// Day page; move a line to another day (same clock time); skip a repeating task's day
day("2026-12-30").push({kind:"heading",text:"AM"},{task:"Reading / DDIA",text:"p. 214",minutes:40,reason:"Left off"},"Tidy inbox")
db.pageLines.find(l=>l.id.startsWith("C3D4")).dayKey="2026-12-31"
db.taskRecurrenceOccurrences.find(o=>o.templateTaskID===task("Piano").id&&o.occurrenceDayKey==="2026-12-30").skippedAt=new Date()
// Log quantity
const g=db.taskQuantityGoals.find(x=>x.taskID===task("Reading").id);db.taskQuantityEntries.push({taskID:g.taskID,quantityGoalID:g.id,amount:25,recordedAt:"2026-12-28T21:00"})
```

## Rules

- **Return**: last expression; after a mutation, `return` it.
- **Dates**: `Date`, ISO+offset/`Z`, or local (`2026-12-28T09:30`). Only `dueAt` (`23:59`) and `history` (`to` inclusive) take `YYYY-MM-DD` alone.
- **Timers**: `start` stops others at the same instant; `{alongside:true}` runs in parallel. Unassigned time is the task `"Unsorted"`/`"未归类"` (ID all zeros). `daily=true` creates today's instance.
- **Repeating tasks**: `start`, `completed`, pins mean the latest day's task; day lines, `addHistory`, `h.taskID` that day's. A day without one is refused. Completed and archived tasks take past time, not timers.
- **Sessions**: one can hold several records. `h.taskID` moves only that record, to a new session with the same note. The note is the session's: `h.note` and `stop(ref,note)` replace it for all. `start` within 60 s of stopping goes on with the old record.
- **Parallel time** counts twice in summed `minutes`; merge overlaps for clock time.
- **Quantities & completion**: `amount` adds to `goal.current`. Its unit cannot change once it has entries; deleting it deletes them. `done` on a line with a step (`text`) keeps the task open. `startsAt` must be on the line's day.

## Views & helpers

- `tasks`, `task(ref)`, `addTask({title,parentID,categoryID,notes,estimatedMinutes,dueAt,remindAt,startDay,goal,daily,checklist,completed,archived})` (`checklist`: an array; `goal`: `targetAmount,unitLabel`, RO `current`; RO: `id,path,category,children,isDailyOccurrence`).
- `history({from,to,task})` (frozen; writable: `startedAt,endedAt,note,taskID`; `minutes` clipped), `addHistory({task,from,to,note})`.
- `timers`, `start(ref,{alongside}?)`, `stop(ref,note?)`, `stopAll()`, `categories`, `category(ref)`, `addCategory({title})`, `inbox` (`title,done`), `addInboxItem(title)`, `quickStart`, `restore(id)`, `console.log`.
- `day("2026-12-30")` (default today): an array; items are text or `{kind,text,task,startsAt,minutes,reason,done}` (`kind`: `text|heading|task`).

## Tables (`db` & `trash`)

RO: `id,createdAt,updatedAt` (+ `deletedAt` in `trash`; `sessions`: `startedAt,endedAt`). `push(row)` sets a missing `row.id`.

```
tasks: title,parentID,sortOrder,colorHex,iconName,estimatedSeconds,startDayKey,dueAt,remindAt,notes,completedAt,archivedAt
taskCategories: title,colorHex,iconName,includesInForecast,sortOrder
taskCategoryAssignments: taskID,categoryID
sessions: taskID,titleSnapshot,source,note
segments: sessionID,taskID,startedAt,endedAt,source (<=1 open/task)
checklistItems: taskID,title,isCompleted,sortOrder,completedAt
checklistItemVisuals: checklistItemID,iconName,colorHex,userEditedAt
inboxItems: title,notes,isCompleted,sortOrder,completedAt,trackedTaskID
countdownEvents: title,date
taskQuantityGoals: taskID,targetAmount,unitLabel
taskQuantityEntries: taskID,quantityGoalID,amount,recordedAt
syncedPreferences: key,value
taskRecurrenceRules: templateTaskID,cadence,interval,weekdayMask,startDayKey,timeZoneIdentifier,isEnabled
taskRecurrenceOccurrences: ruleID,templateTaskID,occurrenceDayKey,timeZoneIdentifier,generatedTaskID,skippedAt
pageLines: dayKey|projectID,kind,text,taskID,startsAt,minutes,reason,completedAt,sortOrder
pomodoroRuns: taskID,sessionID,focusSecondsPlanned,breakSecondsPlanned,longBreakSecondsPlanned,state,startedAt,endedAt,completedFocusRounds,targetRounds
source: manual|timer|pomodoro|shortcut|watch|widget|liveActivity
```

## Output & exits

Stdout: `{"result":...,"changes":["+ tasks ..."],"logs":[...]}`. Stderr: `{"error":{"code","message","line"?}}`. Exits: `1` script/refused, `2` usage, `3` unavailable, `4` conflict: what you changed or deleted (not what you only read) changed meanwhile; run again.
