---- MODULE Reader ----
EXTENDS Naturals

CONSTANTS MaxAsks, Fixed, Mutation

VARIABLES
  busy, wanted, stop, posted, orphan, again,
  wpc, queue, mainPc, frees, uaf,
  epoch, ct, reqEpoch, reqCT, readEpoch, readCT, shownEpoch, shownCT

vars == <<busy, wanted, stop, posted, orphan, again, wpc, queue, mainPc, frees, uaf,
          epoch, ct, reqEpoch, reqCT, readEpoch, readCT, shownEpoch, shownCT>>
ghost == <<epoch, ct, reqEpoch, reqCT, readEpoch, readCT, shownEpoch, shownCT>>

Init ==
  /\ busy = FALSE /\ wanted = FALSE /\ stop = FALSE /\ posted = FALSE
  /\ orphan = FALSE /\ again = FALSE
  /\ wpc = "wait" /\ queue = 0 /\ mainPc = "run" /\ frees = 0 /\ uaf = FALSE
  /\ epoch = 0 /\ ct = FALSE
  /\ reqEpoch = 0 /\ reqCT = FALSE /\ readEpoch = 0 /\ readCT = FALSE
  /\ shownEpoch = 0 /\ shownCT = FALSE

\* App.sample -> Reader.request, after tick has set epoch' and ct'.
Request(e, c) ==
  IF busy
  THEN /\ again' = Fixed
       /\ UNCHANGED <<busy, wanted, reqEpoch, reqCT>>
  ELSE /\ busy' = TRUE /\ wanted' = TRUE
       /\ reqEpoch' = e /\ reqCT' = c
       /\ UNCHANGED again

\* App.tick with no forced sample: the 2 s interval ran out (also heartbeat).
IntervalTick ==
  /\ mainPc = "run"
  /\ Request(epoch, ct)
  /\ UNCHANGED <<stop, posted, orphan, wpc, queue, mainPc, frees, uaf, epoch, ct,
                 readEpoch, readCT, shownEpoch, shownCT>>

\* App.tick where settleQuits saw a quit process exit: last = never_sampled, then sample().
QuitGoneTick ==
  /\ mainPc = "run" /\ epoch < MaxAsks
  /\ epoch' = epoch + 1
  /\ Request(epoch + 1, ct)
  /\ UNCHANGED <<stop, posted, orphan, wpc, queue, mainPc, frees, uaf, ct,
                 readEpoch, readCT, shownEpoch, shownCT>>

\* App.tick after the user opens Processes or CPU: count_threads flips on, last = never_sampled.
ShowThreadsTick ==
  /\ mainPc = "run" /\ ~ct /\ epoch < MaxAsks
  /\ epoch' = epoch + 1 /\ ct' = TRUE
  /\ Request(epoch + 1, TRUE)
  /\ UNCHANGED <<stop, posted, orphan, wpc, queue, mainPc, frees, uaf,
                 readEpoch, readCT, shownEpoch, shownCT>>

\* App.tick on another page: count_threads flips off, no forced sample.
HideThreads ==
  /\ mainPc = "run" /\ ct
  /\ ct' = FALSE
  /\ UNCHANGED <<busy, wanted, stop, posted, orphan, again, wpc, queue, mainPc, frees, uaf,
                 epoch, reqEpoch, reqCT, readEpoch, readCT, shownEpoch, shownCT>>

\* Reader.work: wake under the mutex and take wanted, stop and count_threads.
Wake ==
  /\ wpc = "wait" /\ (wanted \/ stop)
  /\ wanted' = FALSE
  /\ IF stop
     THEN /\ wpc' = "exited"
          /\ posted' = (posted \/ (Mutation = "postOnStop" /\ wanted))
          /\ UNCHANGED <<readEpoch, readCT>>
     ELSE /\ wpc' = "read" /\ posted' = TRUE
          /\ readEpoch' = reqEpoch /\ readCT' = reqCT
  /\ UNCHANGED <<busy, stop, orphan, again, queue, mainPc, frees, uaf,
                 epoch, ct, reqEpoch, reqCT, shownEpoch, shownCT>>

\* Reader.work: reading.read(), then dispatchMain(arrived).
Post ==
  /\ wpc = "read"
  /\ wpc' = "wait" /\ queue' = queue + 1
  /\ UNCHANGED <<busy, wanted, stop, posted, orphan, again, mainPc, frees, uaf, ghost>>

\* Reader.arrived on the main queue. Blocked while the main thread sits in join.
Arrived ==
  /\ queue > 0 /\ mainPc /= "joining"
  /\ queue' = queue - 1
  /\ uaf' = (uaf \/ frees > 0)
  /\ IF orphan
     THEN /\ frees' = frees + 1
          /\ UNCHANGED <<busy, wanted, posted, again, reqEpoch, reqCT, shownEpoch, shownCT>>
     ELSE /\ posted' = FALSE
          /\ shownEpoch' = readEpoch /\ shownCT' = readCT
          /\ UNCHANGED frees
          /\ IF again
             THEN /\ again' = FALSE /\ busy' = TRUE /\ wanted' = TRUE
                  /\ reqEpoch' = epoch /\ reqCT' = ct
             ELSE /\ busy' = FALSE
                  /\ UNCHANGED <<again, wanted, reqEpoch, reqCT>>
  /\ UNCHANGED <<stop, orphan, wpc, mainPc, epoch, ct, readEpoch, readCT>>

\* App.deinit -> Reader.close: set stop and signal, then join.
Close ==
  /\ mainPc = "run"
  /\ stop' = TRUE /\ mainPc' = "joining"
  /\ UNCHANGED <<busy, wanted, posted, orphan, again, wpc, queue, frees, uaf, ghost>>

\* Reader.close after join returns: orphan if a callback is still owed, else free.
Join ==
  /\ mainPc = "joining" /\ wpc = "exited"
  /\ mainPc' = "gone"
  /\ IF posted /\ Mutation /= "freeOnClose" THEN orphan' = TRUE /\ UNCHANGED frees
               ELSE frees' = frees + 1 /\ UNCHANGED orphan
  /\ UNCHANGED <<busy, wanted, stop, posted, again, wpc, queue, uaf, ghost>>

Next ==
  \/ IntervalTick \/ QuitGoneTick \/ ShowThreadsTick \/ HideThreads
  \/ Wake \/ Post \/ Arrived \/ Close \/ Join

Spec == Init /\ [][Next]_vars

TypeOK ==
  /\ wpc \in {"wait", "read", "exited"} /\ mainPc \in {"run", "joining", "gone"}
  /\ queue \in 0..1 /\ frees \in 0..1 /\ epoch \in 0..MaxAsks

NoUseAfterFree == ~uaf
FreedOnce == frees <= 1
NoLeak == (mainPc = "gone" /\ queue = 0 /\ wpc = "exited") => frees = 1
ReadingOwned == wpc = "read" => queue = 0

\* Once the reader is idle, the screen shows a reading taken after the last forced sample.
FreshAfterAsk == (mainPc = "run" /\ ~busy) => shownEpoch = epoch
\* Once the reader is idle on a threads page, the shown reading has thread counts.
ThreadsShown == (mainPc = "run" /\ ~busy /\ ct) => shownCT
====
