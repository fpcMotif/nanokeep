---- MODULE SurfaceLife ----
EXTENDS Naturals

VARIABLES tick, rest, dead, frees, uaf

vars == <<tick, rest, dead, frees, uaf>>

Init == tick = FALSE /\ rest = FALSE /\ dead = FALSE /\ frees = 0 /\ uaf = FALSE

\* src/surface.zig:416-427 requestFrame and scheduleFrameAfter queue tickCb once.
RequestFrame ==
  /\ ~dead /\ ~tick /\ tick' = TRUE
  /\ UNCHANGED <<rest, dead, frees, uaf>>

\* src/surface.zig:428-436 tickCb; src/surface.zig:460-522 frame ends in scheduleRest
\* and may queue the next tick.
TickCb ==
  /\ tick
  /\ uaf' = (uaf \/ frees > 0)
  /\ IF dead
     THEN /\ tick' = FALSE /\ frees' = IF rest THEN frees ELSE frees + 1
          /\ UNCHANGED rest
     ELSE /\ rest' = TRUE /\ tick' \in BOOLEAN
          /\ UNCHANGED frees
  /\ UNCHANGED dead

\* src/surface.zig:443-452 restCb rests or queues itself again.
RestCb ==
  /\ rest
  /\ uaf' = (uaf \/ frees > 0)
  /\ IF dead
     THEN /\ rest' = FALSE /\ frees' = IF tick THEN frees ELSE frees + 1
     ELSE /\ rest' \in BOOLEAN /\ UNCHANGED frees
  /\ UNCHANGED <<tick, dead>>

\* src/surface.zig:272-290 Surface.destroy frees at once only when no callback is queued.
Destroy ==
  /\ ~dead /\ dead' = TRUE
  /\ frees' = IF tick \/ rest THEN frees ELSE frees + 1
  /\ UNCHANGED <<tick, rest, uaf>>

Next == RequestFrame \/ TickCb \/ RestCb \/ Destroy

Spec == Init /\ [][Next]_vars

TypeOK == frees \in 0..2

\* The surface is freed at most once.
FreedOnce == frees <= 1
\* No queued callback runs on a freed surface.
NoCallbackOnFreedSurface == ~uaf
\* A destroyed surface with no callback queued is freed.
FreedWhenQuiet == (dead /\ ~tick /\ ~rest) => frees = 1
====
