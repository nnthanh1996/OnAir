# Rule flows, round 2: weekdays on the Time window condition

Status: draft for review. Follows `2026-10-12-rule-flows-round-1-design.md` (merged).

## Goal

Let a rule match on day of week as well as hour: "Mon–Fri, 09:00–18:00", "weekends", "outside work hours" (the **no** port of the same node). The existing `cond.time` ("Time window") is extended; no new node kind is added.

Out of scope: minute precision (hours only), named reusable schedules, time zones other than the Mac's, holidays, new triggers, new actions.

## Behavior

`cond.time` params:

| Param | Type | Rule |
|---|---|---|
| `from` | int 0…23, **optional** | Start hour (inclusive). |
| `to` | int 0…23, **optional** | End hour (exclusive). |
| `days` | list of `mon`,`tue`,`wed`,`thu`,`fri`,`sat`,`sun`, **optional** | Days the condition can match. Absent = every day. An empty list is invalid (`badParam`); the editor omits the param instead. |

Matching, using the engine's `Calendar` and `event.date`:

- `from`/`to` are both set or both absent. Both absent means "all day". `from == to` is invalid (as today).
- Hours: `from < to` matches `from ≤ hour < to`; `from > to` crosses midnight and matches `hour ≥ from || hour < to` (as today).
- Days: a window that **crosses midnight belongs to the day it starts on**. With `days = mon…fri` and `22–06`, Friday 23:00 and Saturday 02:00 match; Saturday 23:00 and Monday 02:00 do not. Implementation: for the post-midnight part (`hour < to` of a crossing window) test the previous day.
- With `days` set and no hours, the condition matches the whole of those days.
- Unknown day names are a validation error, never silently ignored.
- Weekday is read from the Mac's calendar in local time, at the event's own timestamp. No time zones, no holidays.

### Back-compatibility

- A stored flow with only `from` and `to` runs exactly as before. Nothing is migrated.
- `from` without `to` (or the reverse) stays invalid (`missingParam` for the missing one), as the existing validator tests expect.
- `Catalog.newKindIDs` is unchanged (no new kind); the new params are the only change to the kind.

## Layers

- **Catalog** (`CatalogV1.swift`): `from`/`to` become `required: false`; add `days` as a `.list` param. A day-name check lives in the validator because `.list` accepts any non-empty list.
- **Validator** (`Validator.swift`): for `cond.time`: both-or-neither hours, `from != to`, every `days` entry in the seven names, no duplicates.
- **Engine** (`Engine.swift`, `cond.time` case): the matching above. Pure; takes the existing injected `Calendar`.
- **Presentation** (`Presentation.swift`): summary/caption reads "Mon–Fri · 09:00–18:00", "Weekends · all day", "Every day · 22:00–07:00". Consecutive days collapse to a range; Sat+Sun reads "Weekends"; Mon–Fri reads "Weekdays".
- **Editor** (glass, same style as the state inspector): a row of seven glass day chips (all off = every day), an "All day" toggle, and two hour steppers shown when "All day" is off. The inspector one-line explanation restates the rule in words.
- **Dry run** (`DryRun.swift`, panel): the sample event gets a date. The panel adds a "Pretend it's…" day-and-hour picker (default: now) so out-of-hours paths can be tested without waiting. It only changes the sample event's `date`; history stays empty as in Round 1.
- **Authoring** (`FlowSpec.swift`, `FlowPrompt.swift`): authored settings accept `days` (comma-separated names) and optional `from`/`to`; the prompt text describes them. Errors reuse `AuthoringFailure.badSetting`.

## Edge cases and tests

Pinned by tests (OnAirFlowTests, HostCoreTests):

1. Legacy `from`/`to` flows: same results as before across the existing cases.
2. `days` only: matches all hours of listed days, none of the others.
3. Crossing-midnight window with `days`: Friday 23:00 yes, Saturday 02:00 yes, Saturday 23:00 no, Monday 02:00 no.
4. `from` without `to` rejected; `from == to` rejected; unknown day name rejected; duplicate day rejected.
5. Editor with all day chips off removes `days`; a stored empty list is rejected as `badParam`.
6. Calendar with a non-Monday first weekday still maps names to the right days (use fixed `Calendar.Component.weekday` values, not `firstWeekday`).
7. Caption formats: Weekdays, Weekends, a range, a non-consecutive set ("Mon, Wed, Fri"), all-day, hours only.
8. FlowSpec: `days: "mon, fri"` builds; `days: "monday"` and `days: "mon,xyz"` throw `badSetting`.
9. Dry run: changing the pretend date flips the yes/no outcome; the real clock and history are untouched.

## Review focus

- Midnight-crossing day ownership (the one subtle rule).
- Old flows with only `from`/`to` must keep matching identically.
- The editor must never write an empty `days` list as a param (omit it instead), since `.list` rejects empty values.
- Weekday math must not depend on the user's locale `firstWeekday`.
