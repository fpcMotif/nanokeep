import { mount } from "nsh";
import { Window } from "nsh/desktop";
import { Bench, Dashboard, Launch, type SortKey } from "nanokeep-native";
import { COLUMNS, ProcessesPage, type Hooks } from "./src/Processes";
import { createProcesses, type Processes } from "./src/store";

const SETTLE = 1000;
const PRESS_LIMIT = 10000;

const sleep = (ms: number) => new Promise<void>((resolve) => setTimeout(resolve, ms));

function benchHooks(): { hooks: Hooks; run: (processes: Processes, total: number) => Promise<void> } {
  const headers = new Map<SortKey, unknown>();
  let pressed: (() => void) | undefined;
  return {
    hooks: {
      headerRef: (key, node) => headers.set(key, node),
      onSorted: () => pressed?.(),
    },
    run: async (processes, total) => {
      await processes.sampleNow();
      await sleep(SETTLE);
      await processes.sampleNow();
      processes.show.set("all");
      await sleep(SETTLE);
      Bench.begin();
      for (let done = 0; done < total; done++) {
        const key = COLUMNS[done % COLUMNS.length]!.key;
        const node = headers.get(key);
        if (node === undefined) throw new Error(`no header for ${key}`);
        const handled = new Promise<void>((resolve, reject) => {
          const limit = setTimeout(() => reject(new Error(`no press on ${key}`)), PRESS_LIMIT);
          pressed = () => {
            clearTimeout(limit);
            resolve();
          };
        });
        await Promise.all([Bench.press(node as Parameters<typeof Bench.press>[0]), handled.then(() => Bench.mark())]);
      }
      Bench.finish();
    },
  };
}

function App() {
  const total = Launch.bench();
  const bench = total === null ? null : benchHooks();
  let ready = Launch.readyWanted();
  const processes = createProcesses(Launch.fixture() ? Dashboard.fixture() : new Dashboard(), {
    live: total === null,
    onSample: () => {
      if (!ready) return;
      ready = false;
      Bench.ready().catch((error) => Bench.fail(String(error)));
    },
  });
  if (bench !== null && total !== null) {
    bench.run(processes, total).catch((error) => Bench.fail(String(error)));
  }
  return <ProcessesPage processes={processes} hooks={bench?.hooks} />;
}

mount(() => (
  <Window
    id="main"
    title="nanokeep NSH"
    defaultSize={{ width: 1100, height: 720 }}
    minSize={{ width: 860, height: 520 }}
    titleBar={{ style: "hidden", height: 60 }}
  >
    {App}
  </Window>
));
