---- MODULE Frame ----
EXTENDS Naturals

CONSTANTS MaxSamples, MaxLists, Fixed

VARIABLES
  page, pc, procsV, tableV, everyoneV, everyoneDirty,
  listV, rowsV, listing, sel, confirmQuit,
  staleRows, staleTargets, staleEveryone, staleAppRows, wrongQuit

vars == <<page, pc, procsV, tableV, everyoneV, everyoneDirty, listV, rowsV, listing,
          sel, confirmQuit, staleRows, staleTargets, staleEveryone, staleAppRows, wrongQuit>>
ghost == <<staleRows, staleTargets, staleEveryone, staleAppRows, wrongQuit>>

Pages == {"processes", "summary", "apps", "other"}

\* src/app.zig:305-310, needsEveryone: overview, cpu, memory, disk, energy.
NeedsEveryone(p) == p = "summary"

Init ==
  /\ page = "summary" /\ pc = "idle"
  /\ procsV = 0 /\ tableV = 0 /\ everyoneV = 0 /\ everyoneDirty = FALSE
  /\ listV = 0 /\ rowsV = 0 /\ listing = FALSE
  /\ sel = "none" /\ confirmQuit = FALSE
  /\ staleRows = FALSE /\ staleTargets = FALSE /\ staleEveryone = FALSE
  /\ staleAppRows = FALSE /\ wrongQuit = FALSE

\* src/app.zig:331-338, refreshForPage. Only the page on screen is rebuilt.
\* Fixed also rebuilds the process table while a row is picked.
Refresh(p) ==
  /\ tableV' = IF p = "processes" \/ (Fixed /\ sel /= "none") THEN procsV ELSE tableV
  /\ rowsV' = IF p = "apps" THEN listV ELSE rowsV
  /\ IF everyoneDirty /\ NeedsEveryone(p)
     THEN everyoneV' = procsV /\ everyoneDirty' = FALSE
     ELSE UNCHANGED <<everyoneV, everyoneDirty>>

\* src/app.zig:633-646 Reader.arrived -> finishSample -> sampled (src/app.zig:312-324).
\* It lands on the main queue between two frames and replaces sampler.procs.
SampleArrives ==
  /\ pc = "idle" /\ procsV < MaxSamples
  /\ procsV' = procsV + 1
  /\ IF NeedsEveryone(page)
     THEN everyoneV' = procsV + 1 /\ everyoneDirty' = FALSE
     ELSE everyoneDirty' = TRUE /\ UNCHANGED everyoneV
  /\ UNCHANGED <<page, pc, tableV, listV, rowsV, listing, sel, confirmQuit, ghost>>

\* src/apps.zig:276-289 Inventory.listed replaces apps; src/app.zig:198-204 only bumps apps_version.
ListingLands ==
  /\ pc = "idle" /\ listing
  /\ listV' = listV + 1 /\ listing' = FALSE
  /\ UNCHANGED <<page, pc, procsV, tableV, everyoneV, everyoneDirty, rowsV, sel, confirmQuit, ghost>>

\* src/view.zig:69 the frame starts with App.tick, which ends in refreshForPage (src/app.zig:235).
FrameTick ==
  /\ pc = "idle" /\ pc' = "ticked"
  /\ Refresh(page)
  /\ UNCHANGED <<page, procsV, listV, listing, sel, confirmQuit, ghost>>

\* src/view.zig:98-102 Command-1..9 change the page with no dialog guard;
\* src/view.zig:157-160 a sidebar click does the same. Both run after tick.
\* Fixed runs refreshForPage again after them (src/view.zig:76).
Navigate ==
  /\ pc = "ticked" /\ pc' = "keyed"
  /\ \E p \in Pages :
       /\ page' = p
       /\ IF Fixed THEN Refresh(p)
          ELSE UNCHANGED <<tableV, rowsV, everyoneV, everyoneDirty>>
  /\ UNCHANGED <<procsV, listV, listing, sel, confirmQuit, ghost>>

\* src/view.zig:106-109 Escape clears the pick when no dialog asks.
Escape ==
  /\ pc = "ticked" /\ pc' = "keyed"
  /\ sel /= "none" /\ ~confirmQuit
  /\ sel' = "none"
  /\ UNCHANGED <<page, procsV, tableV, everyoneV, everyoneDirty, listV, rowsV, listing, confirmQuit, ghost>>

\* src/view.zig:78-90 the page body draws from the tables as they are now.
\* processes: src/view_procs.zig:60,81 rows index sampler.procs through table.members.
\* summary:   src/view_card.zig:403,464 group rows of the everyone table.
\* apps:      src/view_apps.zig:65,71-74 app_rows index inventory.apps.
Draw ==
  /\ pc = "keyed" /\ pc' = "drawn"
  /\ staleRows' = (staleRows \/ (page = "processes" /\ tableV /= procsV))
  /\ staleEveryone' = (staleEveryone \/ (NeedsEveryone(page) /\ everyoneV /= procsV))
  /\ staleAppRows' = (staleAppRows \/ (page = "apps" /\ rowsV /= listV))
  /\ UNCHANGED <<page, procsV, tableV, everyoneV, everyoneDirty, listV, rowsV, listing,
                 sel, confirmQuit, staleTargets, wrongQuit>>

\* src/view_procs.zig:94-96 a row click picks a group or one process.
PickRow(s) ==
  /\ pc = "keyed" /\ page = "processes" /\ ~confirmQuit
  /\ sel' = s
  /\ UNCHANGED <<page, pc, procsV, tableV, everyoneV, everyoneDirty, listV, rowsV, listing, confirmQuit, ghost>>

\* src/view_procs.zig:33-41 Quit and Force Quit open the dialog when something is picked.
AskQuit ==
  /\ pc = "keyed" /\ page = "processes" /\ sel /= "none" /\ ~confirmQuit
  /\ confirmQuit' = TRUE
  /\ UNCHANGED <<page, pc, procsV, tableV, everyoneV, everyoneDirty, listV, rowsV, listing, sel, ghost>>

\* src/view_apps.zig:39-43 Reload; src/apps.zig:262 load refuses while a listing runs.
Reload ==
  /\ pc = "keyed" /\ page = "apps" /\ ~listing /\ listV < MaxLists /\ ~confirmQuit
  /\ listing' = TRUE /\ rowsV' = listV
  /\ UNCHANGED <<page, pc, procsV, tableV, everyoneV, everyoneDirty, listV, sel, confirmQuit, ghost>>

\* src/view.zig:92 the quit dialog code runs on every page, every frame.
\* src/view_procs.zig:138 -> src/app.zig:447-455 quitTargets reads table.members
\* against sampler.procs for a picked group (src/groups.zig:165-170).
\* src/view_procs.zig:146 OK calls quitSelected (src/app.zig:464-502).
Dialog ==
  /\ pc = "drawn" /\ pc' = "idle"
  /\ staleTargets' = (staleTargets \/ (sel = "group" /\ tableV /= procsV))
  /\ \/ UNCHANGED <<sel, confirmQuit, wrongQuit>>
     \/ /\ confirmQuit /\ confirmQuit' = FALSE
        /\ UNCHANGED <<sel, wrongQuit>>
     \/ /\ confirmQuit /\ confirmQuit' = FALSE /\ sel' = "none"
        /\ wrongQuit' = (wrongQuit \/ (sel = "group" /\ tableV /= procsV))
  /\ UNCHANGED <<page, procsV, tableV, everyoneV, everyoneDirty, listV, rowsV, listing,
                 staleRows, staleEveryone, staleAppRows>>

Next ==
  \/ SampleArrives \/ ListingLands \/ FrameTick \/ Navigate \/ Escape \/ Draw
  \/ PickRow("group") \/ PickRow("pid") \/ AskQuit \/ Reload \/ Dialog

Spec == Init /\ [][Next]_vars

TypeOK ==
  /\ page \in Pages /\ pc \in {"idle", "ticked", "keyed", "drawn"}
  /\ procsV \in 0..MaxSamples /\ tableV \in 0..MaxSamples /\ everyoneV \in 0..MaxSamples
  /\ listV \in 0..MaxLists /\ rowsV \in 0..MaxLists
  /\ sel \in {"none", "group", "pid"}

\* The Processes page draws rows built from the sample it reads.
ProcessRowsMatchSample == ~staleRows
\* The quit dialog works out its pids from a table built from the sample it reads.
QuitTargetsMatchSample == ~staleTargets
\* The summary pages draw the top-process list built from the sample it reads.
EveryoneMatchesSample == ~staleEveryone
\* The Apps page draws rows built from the app list it reads.
AppRowsMatchList == ~staleAppRows
\* Quit signals the processes of the group the user picked.
QuitHitsThePick == ~wrongQuit
====
