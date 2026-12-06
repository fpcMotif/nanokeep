---- MODULE CleanDialog ----
EXTENDS Naturals

CONSTANTS MaxScans, Fixed

VARIABLES
  phase, scanned, again, stop, posted, full, scanGen, deniedSeen,
  confirmClean, dialogGen, guide, access,
  scanUnderDialog, cleanDropped, cleanedOther

vars == <<phase, scanned, again, stop, posted, full, scanGen, deniedSeen,
          confirmClean, dialogGen, guide, access, scanUnderDialog, cleanDropped, cleanedOther>>

Init ==
  /\ phase = "idle" /\ scanned = FALSE /\ again = FALSE /\ stop = FALSE
  /\ posted = FALSE /\ full = FALSE /\ scanGen = 0 /\ deniedSeen = FALSE
  /\ confirmClean = FALSE /\ dialogGen = 0 /\ guide = "idle" /\ access = FALSE
  /\ scanUnderDialog = FALSE /\ cleanDropped = FALSE /\ cleanedOther = FALSE

\* src/cleaner.zig:516-526 scan() with no job: clear the categories and start a scan job.
\* A category reads as denied when its folder does not open (src/cleaner.zig:246-249).
StartScan(asking) ==
  /\ phase' = "scanning" /\ scanned' = FALSE /\ again' = FALSE
  /\ stop' = FALSE /\ posted' = FALSE /\ scanGen' = scanGen + 1
  /\ deniedSeen' = ~access
  /\ scanUnderDialog' = (scanUnderDialog \/ asking)
  /\ UNCHANGED full

\* src/cleaner.zig:510-527 Cleaner.scan.
ScanCall(asking) ==
  IF phase = "idle" THEN StartScan(asking)
  ELSE /\ again' = TRUE /\ stop' = (stop \/ phase = "scanning")
       /\ UNCHANGED <<phase, scanned, posted, full, scanGen, deniedSeen, scanUnderDialog>>

\* src/view.zig:104-105 Command-R scans when no confirm dialog asks.
\* The Scan buttons (src/view_clean.zig:71,140) do the same from idle.
AskScan ==
  /\ ~confirmClean
  /\ ScanCall(FALSE)
  /\ UNCHANGED <<confirmClean, dialogGen, guide, access, cleanDropped, cleanedOther>>

\* src/view_clean.zig:141 -> src/cleaner.zig:529-535 Cancel. The button sits behind an open dialog.
Cancel ==
  /\ phase = "scanning" /\ ~confirmClean
  /\ stop' = TRUE /\ again' = FALSE
  /\ UNCHANGED <<phase, scanned, posted, full, scanGen, deniedSeen, confirmClean, dialogGen,
                 guide, access, scanUnderDialog, cleanDropped, cleanedOther>>

\* src/cleaner.zig:390-415 Job.work: the worker ends and posts finished.
\* A stop seen at a check (src/cleaner.zig:406,411) leaves categories out; a later stop does not.
WorkerEnds ==
  /\ phase /= "idle" /\ ~posted
  /\ posted' = TRUE
  /\ \E f \in BOOLEAN :
       /\ (f \/ (phase = "scanning" /\ stop))
       /\ full' = f
  /\ UNCHANGED <<phase, scanned, again, stop, scanGen, deniedSeen, confirmClean, dialogGen,
                 guide, access, scanUnderDialog, cleanDropped, cleanedOther>>

\* src/cleaner.zig:619-643 Cleaner.complete on the main queue.
Complete ==
  /\ posted
  /\ IF phase = "cleaning" \/ again
     THEN StartScan(confirmClean)
     ELSE /\ phase' = "idle" /\ scanned' = full /\ posted' = FALSE /\ stop' = FALSE
          /\ UNCHANGED <<again, full, scanGen, deniedSeen, scanUnderDialog>>
  /\ UNCHANGED <<confirmClean, dialogGen, guide, access, cleanDropped, cleanedOther>>

\* src/view_clean.zig:53-57,143-145 the Clean button shows only in found: idle and scanned.
OpenDialog ==
  /\ phase = "idle" /\ scanned /\ ~confirmClean
  /\ confirmClean' = TRUE /\ dialogGen' = scanGen
  /\ UNCHANGED <<phase, scanned, again, stop, posted, full, scanGen, deniedSeen, guide, access,
                 scanUnderDialog, cleanDropped, cleanedOther>>

\* src/view_clean.zig:414-415 OK calls clean(); src/cleaner.zig:560-561 clean returns when a job runs.
DialogOK ==
  /\ confirmClean /\ confirmClean' = FALSE
  /\ IF phase /= "idle"
     THEN /\ cleanDropped' = TRUE
          /\ UNCHANGED <<phase, posted, stop, cleanedOther>>
     ELSE /\ phase' = "cleaning" /\ posted' = FALSE /\ stop' = FALSE
          /\ cleanedOther' = (cleanedOther \/ scanGen /= dialogGen)
          /\ UNCHANGED cleanDropped
  /\ UNCHANGED <<scanned, again, full, scanGen, deniedSeen, dialogGen, guide, access, scanUnderDialog>>

DialogCancel ==
  /\ confirmClean /\ confirmClean' = FALSE
  /\ UNCHANGED <<phase, scanned, again, stop, posted, full, scanGen, deniedSeen, dialogGen,
                 guide, access, scanUnderDialog, cleanDropped, cleanedOther>>

\* src/app.zig:532-535 App.accessGranted calls cleaner.scan() with no dialog guard.
\* Fixed closes the clean dialog first.
Granted ==
  /\ guide' = "granted"
  /\ IF Fixed
     THEN confirmClean' = FALSE /\ ScanCall(FALSE)
     ELSE UNCHANGED confirmClean /\ ScanCall(confirmClean)
  /\ UNCHANGED <<dialogGen, access, cleanDropped, cleanedOther>>

\* src/view_clean.zig:356 -> src/app.zig:523-530 -> src/fda.zig:66-80 Guide.begin.
\* The button shows on a category that read as denied, and sits behind an open dialog.
AllowAccess ==
  /\ deniedSeen /\ ~confirmClean
  /\ IF access THEN Granted
     ELSE /\ guide' = "guiding"
          /\ UNCHANGED <<phase, scanned, again, stop, posted, full, scanGen, deniedSeen,
                         confirmClean, dialogGen, access, scanUnderDialog, cleanDropped, cleanedOther>>

\* The user turns Full Disk Access on in System Settings.
UserGrants ==
  /\ ~access /\ access' = TRUE
  /\ UNCHANGED <<phase, scanned, again, stop, posted, full, scanGen, deniedSeen,
                 confirmClean, dialogGen, guide, scanUnderDialog, cleanDropped, cleanedOther>>

\* src/fda.zig:77-79 a 0.5 s timer calls poll; src/fda.zig:82-92 poll grants when access is on.
GuidePoll ==
  /\ guide = "guiding" /\ access
  /\ Granted

\* src/fda.zig:107-109 the panel's close button.
GuideDismiss ==
  /\ guide = "guiding" /\ guide' = "idle"
  /\ UNCHANGED <<phase, scanned, again, stop, posted, full, scanGen, deniedSeen,
                 confirmClean, dialogGen, access, scanUnderDialog, cleanDropped, cleanedOther>>

Next ==
  \/ AskScan \/ Cancel \/ WorkerEnds \/ Complete
  \/ OpenDialog \/ DialogOK \/ DialogCancel
  \/ AllowAccess \/ UserGrants \/ GuidePoll \/ GuideDismiss

Spec == Init /\ [][Next]_vars

Bound == scanGen <= MaxScans

TypeOK ==
  /\ phase \in {"idle", "scanning", "cleaning"} /\ guide \in {"idle", "guiding", "granted"}
  /\ scanGen \in 0..(MaxScans + 1) /\ dialogGen \in 0..(MaxScans + 1)

\* While the clean dialog asks, no scan starts and empties the list under it.
NoScanStartsUnderCleanDialog == ~scanUnderDialog
\* A click on the dialog's Clean button starts a clean.
ConfirmedCleanRuns == ~cleanDropped
\* The clean acts on the scan the dialog was opened on.
CleanUsesTheScanTheDialogShowed == ~cleanedOther
\* A scan asked for during a job is remembered only while that job exists.
AgainOnlyWithJob == phase = "idle" => ~again
\* A finished scan has applied every category.
FoundMeansFullScan == (phase = "idle" /\ scanned) => full
====
