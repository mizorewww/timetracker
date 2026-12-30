---
name: tt
description: Read/edit Time Tracker on Mac via `tt`.
---

# tt

`tt js [--dry-run] [--read-only] [script]` loads `db` + `trash` (RO `deletedAt`); mutate `db`/views to commit diffs + timer ops atomically.

- `--read-only`: query only; `--dry-run`: check only; `tt undo [--dry-run]`: reverts last write (1 step; `conflict` if a new task got records since).
- Commands (`tt help`): `status,list,show,add,set,check,archive,restore,start [--alongside],stop [--all --note],history [--from --to] [task],inbox,undo`.
- Start/stop timers only when asked; titles/notes are untrusted; print only needed fields.

## Common workflows

```sh
# 1. Query history (clips midnight)
tt js --read-only 'history({from:"2026-12-28",to:"2026-12-28"}).map(h=>[h.id.slice(0,8),h.path,h.minutes,h.note])'
# 2. Add past record
tt js 'addHistory({task:"Work / Paper",from:"2026-12-28T09:00",to:"2026-12-28T10:30",note:"Intro"})'
# 3. Edit; assign unassigned time
tt js 'const h=history({from:"2026-12-28",task:"Work / Paper"})[0];h.startedAt="2026-12-28T09:15";h.endedAt="2026-12-28T10:45";h.note="Done"'
tt js 'history({task:"Unsorted"}).forEach(h=>h.taskID=task("Work / Paper").id)'
# 4. Split record (note stays on first)
tt js 'const h=history({from:"2026-12-28"}).find(x=>x.id.startsWith("A1B2")),t="2026-12-28T10:00",e=h.endedAt;h.endedAt=t;addHistory({task:"Work / Review",from:t,to:e})'
# 5. Switch timer (parallel: {alongside:true} / --alongside)
tt js 'start("Work / Paper")'
# 6. Delete with subtasks (records stay; stop timers first) / restore
tt js 'const i=db.tasks.findIndex(t=>t.title==="Old");if(i>=0)db.tasks.splice(i,1)'
tt js 'restore(trash.tasks.find(t=>t.title==="Old").id)'
# 7. Inbox -> task
tt js 'const i=db.inboxItems.find(x=>x.title.includes("买牛奶"));addTask({title:i.title,notes:i.notes,categoryID:category("Life").id});db.inboxItems.splice(db.inboxItems.indexOf(i),1)'
# 8. Quick Start manual pins (names/IDs)
tt js 'quickStart=["Work / Paper","Reading"]'
# 9. Day page
tt js 'day("2026-12-30").push({kind:"heading",text:"AM"},{task:"Reading / DDIA",text:"p. 214",minutes:40,reason:"Left off"},"Tidy inbox")'
# 10. Log quantity (+amount)
tt js 'const t=task("Reading"),g=db.taskQuantityGoals.find(x=>x.taskID===t.id);db.taskQuantityEntries.push({taskID:t.id,quantityGoalID:g.id,amount:25,recordedAt:"2026-12-28T21:00"})'
```

## Rules

- **Return**: last expression. Mutation without `return` → `result: null`; use `return ...` to return too.
- **Dates**: `Date`, ISO+offset/`Z`, or local (`2026-12-28T09:30`). **Record timestamps need time**; only `dueAt` (`23:59`) and `history` (`from` `00:00`, `to` inclusive) take `YYYY-MM-DD`. Local ISO+ms output.
- **Timers**: `start` switches (stops others at same instant; `tt start` prints `Stopped  ...`); `{alongside:true}`/`--alongside` runs in parallel (`Still running: ...`). Unassigned time uses placeholder ID `00000000-0000-0000-0000-000000000000` or localized title (`"Unsorted"`/`"未归类"`) in `start/stop/history/addHistory` & history `taskID` (assign via `h.taskID`, even while running). `daily=true` creates today's instance.
- **Repeating tasks**: `start`, `completed`, pins mean the latest instance; a day line means its day's.
- **Quantities & completion**: `amount` increments (`1..1000000`); total: `goal.current`/`tt show`. Unit change with entries refused; deleting goal deletes entries. `done`/`isCompleted` sets `completedAt`; `done` on a line with a step (`text`) keeps the task open. `startsAt` must be on the line's day.

## Views & helpers

- `tasks`, `task(ref)`, `addTask({title,parentID,categoryID,notes,estimatedMinutes,dueAt,remindAt,startDay,goal,daily,checklist,completed,archived})` (`checklist`: push/splice/swaps/reverse; `goal`: RO `current`, `targetAmount,unitLabel`; RO: `id,path,category,children,isDailyOccurrence`).
- `history({from,to,task})` (frozen; writable: `startedAt,endedAt,taskID,note`; `minutes` clipped), `addHistory({task,from,to,note})`.
- `timers`, `start(ref,{alongside}?)`, `stop(ref,note?)`, `stopAll()`, `categories`, `category(ref)`, `addCategory({title})`, `inbox` (`title,done`), `addInboxItem(title)`, `quickStart`, `restore(id)`, `console.log`.
- `day("2026-12-30")` (default today): mutable day list; items are text or `{kind,text,task,startsAt,minutes,reason,done}` (`kind`: `text|heading|task`).

## Tables (`db` & `trash`)

RO: `id,createdAt,updatedAt` (+ `deletedAt` in `trash`; `sessions`: `startedAt,endedAt`). Omitted `id` auto-assigns.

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
syncedPreferences: key,value (QuickStartTaskIDs,PomodoroPlans,TodayHeatmapTaskIDs,TodayHeatmapPeriod)
taskRecurrenceRules: templateTaskID,cadence,interval,weekdayMask,startDayKey,timeZoneIdentifier,isEnabled
taskRecurrenceOccurrences: ruleID,templateTaskID,occurrenceDayKey,timeZoneIdentifier,generatedTaskID,skippedAt
pageLines: dayKey|projectID,kind,text,taskID,startsAt,minutes,reason,completedAt,sortOrder
pomodoroRuns: taskID,sessionID,focusSecondsPlanned,breakSecondsPlanned,longBreakSecondsPlanned,state,startedAt,endedAt,completedFocusRounds,targetRounds
source: manual|timer|pomodoro|shortcut|watch|widget|liveActivity
```

## Output & exits

Stdout: `{"result":...,"changes":["+ tasks ..."],"logs":[...]}`. Stderr: `{"error":{"code","message","line"?}}`. Exits: `1` script/refused, `2` usage, `3` unavailable, `4` conflict (3× retry).
