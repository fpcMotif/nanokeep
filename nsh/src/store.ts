import { batch, cleanup, computed, signal, untracked } from "nsh";
import type { Dashboard, ShowKey, SortKey } from "nanokeep-native";

export const SAMPLE_EVERY = 2000;

export const SHOWS: { key: ShowKey; label: string }[] = [
  { key: "all", label: "All" },
  { key: "apps", label: "Apps" },
  { key: "mine", label: "Mine" },
  { key: "system", label: "System" },
];

const ASCENDS_FIRST: SortKey[] = ["name", "user", "pid"];

export function createProcesses(dashboard: Dashboard, options: { live: boolean; onSample?: () => void }) {
  const version = signal(0);
  const show = signal<ShowKey>("mine");
  const sort = signal<SortKey>("memory");
  const reversed = signal(false);
  const query = signal("");
  const expanded = signal<string[]>([]);

  const listing = computed(() => {
    version();
    return dashboard.list({ show: show(), sort: sort(), reversed: reversed(), query: query(), expanded: expanded() });
  });

  let alive = true;
  let timer: ReturnType<typeof setTimeout> | undefined;

  async function sampleNow() {
    await dashboard.sample();
    if (alive) version.update((v) => v + 1);
  }

  async function tick() {
    try {
      await sampleNow();
      options.onSample?.();
    } catch (error) {
      console.error(error);
    }
    if (alive) timer = setTimeout(() => void tick(), SAMPLE_EVERY);
  }

  if (options.live) void tick();
  cleanup(() => {
    alive = false;
    if (timer !== undefined) clearTimeout(timer);
  });

  return {
    listing,
    show,
    sort,
    reversed,
    query,
    sampleNow,
    arrow: (key: SortKey) => {
      if (sort() !== key) return "";
      return ASCENDS_FIRST.includes(key) !== reversed() ? " ↑" : " ↓";
    },
    sortBy: (key: SortKey) =>
      batch(() => {
        reversed.set(untracked(sort) === key && !untracked(reversed));
        sort.set(key);
      }),
    toggle: (id: string) =>
      expanded.update((ids) => (ids.includes(id) ? ids.filter((other) => other !== id) : [...ids, id])),
  };
}

export type Processes = ReturnType<typeof createProcesses>;
