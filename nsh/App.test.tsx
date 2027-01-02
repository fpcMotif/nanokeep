import { expect, open, test } from "nsh/test";
import type { App, OpenOptions } from "nsh/test";
import { Launch } from "nanokeep-native";

const TODO = [
  "overview-page",
  "sidebar",
  "cpu-page",
  "memory-page",
  "gpu-page",
  "disk-page",
  "network-page",
  "energy-page",
  "history-range",
  "fuzzy-search",
  "quit-process",
  "thread-demand",
  "apps-page",
  "uninstall",
  "cleanup-scan",
  "cleanup-run",
  "worktrees",
  "disk-access",
  "about-page",
  "hidden-idle",
];

let done = 0;

function parity(id: string, body: () => Promise<void>) {
  test(id, async () => {
    await body();
    done += 1;
  });
}

function fixture(options: OpenOptions = {}, modules: Record<string, unknown> = {}) {
  return open("./App.tsx", {
    width: 1100,
    height: 720,
    platform: "macos",
    colorScheme: "dark",
    ...options,
    modules: { "nanokeep-native": { "Launch.fixture": true, ...modules } },
  });
}

function top(app: App, id: string): number {
  const box = app.layout(`id:${id}`);
  if (box === null) throw new Error(`${id} is not on screen`);
  return box.y;
}

function shownAs(app: App, id: string, text: string) {
  return app.waitUntil(() => app.accessibility(`id:${id}`)?.name === text);
}

parity("my-processes", async () => {
  const app = await fixture();
  await app.waitFor("text:205 shown in 203 groups · 207 in all");
  expect(app.shows("id:name-Editor")).toBe(true);
  expect(app.shows("id:name-Atlas")).toBe(true);
  expect(app.shows("id:name-mds")).toBe(false);
  expect(app.shows("text:205 of 207 processes")).toBe(true);
  expect(top(app, "name-Editor")).toBeLessThan(top(app, "name-Atlas"));
});

parity("sort", async () => {
  const app = await fixture();
  await app.waitFor("text:Memory ↓");
  await app.press("id:sort-cpu");
  await app.waitFor("text:% CPU ↓");
  await app.waitUntil(() => top(app, "name-Atlas") < top(app, "name-Editor"));
  await app.press("id:sort-cpu");
  await app.waitFor("text:% CPU ↑");
  await app.waitFor("id:name-Atlas", { state: "gone" });
  await app.press("id:sort-name");
  await app.waitFor("text:Name ↑");
  await app.waitUntil(() => top(app, "name-Atlas") < top(app, "name-Editor"));
  await app.press("id:sort-name");
  await app.waitFor("text:Name ↓");
  await app.waitUntil(() => app.shows("id:name-zsh") && !app.shows("id:name-Atlas"));
  for (const [key, title] of [
    ["threads", "Threads ↓"],
    ["disk", "Disk ↓"],
    ["time", "CPU Time ↓"],
    ["pid", "PID ↑"],
    ["user", "User ↑"],
  ]) {
    await app.press(`id:sort-${key}`);
    await app.waitFor(`text:${title}`);
  }
});

parity("groups", async () => {
  const app = await fixture();
  await app.waitFor("id:toggle-Atlas");
  expect(app.shows("id:member-102")).toBe(false);
  await app.press("id:toggle-Atlas");
  await app.waitFor("id:member-102");
  expect(app.shows("id:member-103")).toBe(true);
  expect(top(app, "member-102")).toBeGreaterThan(top(app, "name-Atlas"));
  await app.press("id:toggle-Atlas");
  await app.waitFor("id:member-102", { state: "gone" });
});

parity("show-filter", async () => {
  const app = await fixture();
  await app.press("id:show-all");
  await app.waitFor("text:207 shown in 205 groups · 207 in all");
  expect(app.shows("id:name-mds")).toBe(true);
  await app.press("id:show-apps");
  await app.waitFor("text:4 shown in 2 groups · 207 in all");
  expect(app.shows("id:name-zsh")).toBe(false);
  await app.press("id:show-system");
  await app.waitFor("text:2 shown in 2 groups · 207 in all");
  expect(app.shows("id:name-launchd")).toBe(true);
  expect(app.shows("id:name-Editor")).toBe(false);
  await app.press("id:show-mine");
  await app.waitFor("text:205 shown in 203 groups · 207 in all");
});

parity("search", async () => {
  const app = await fixture();
  await app.type("id:search", "atlas");
  await app.waitFor("text:3 shown in 1 groups · 207 in all");
  expect(app.shows("id:name-Atlas")).toBe(true);
  expect(app.shows("id:name-Editor")).toBe(false);
  await app.clear("id:search");
  await app.type("id:search", "nomatch");
  await app.waitFor("text:No processes match");
  await app.clear("id:search");
  await app.waitFor("id:name-Editor");
});

parity("long-list", async () => {
  const app = await fixture();
  await app.waitFor("id:name-Editor");
  expect(app.shows("id:name-worker-200")).toBe(false);
  await app.scroll("id:processes", 10000);
  await app.waitFor("id:name-worker-200");
  expect(app.shows("id:name-Editor")).toBe(false);
});

parity("live-sample", async () => {
  const app = await fixture({ clock: {} });
  await shownAs(app, "cpu-Atlas", "54.5");
  await app.clock!.runFor(1900);
  expect(app.accessibility("id:cpu-Atlas")?.name).toBe("54.5");
  await app.clock!.runFor(200);
  await shownAs(app, "cpu-Atlas", "64.5");
});

test("bench marks every requested header press", async () => {
  const total = 10;
  const keys = ["name", "cpu", "memory", "threads", "disk", "time", "pid", "user"];
  let presses = 0;
  let marks = 0;
  let finished = false;
  const app = await fixture(
    {},
    {
      "Launch.bench": total,
      "Bench.begin": () => {},
      "Bench.press": () => {
        presses += 1;
      },
      "Bench.mark": () => {
        marks += 1;
      },
      "Bench.finish": () => {
        finished = true;
      },
    },
  );
  for (let at = 0; at < total; at++) {
    await app.waitUntil(() => presses === at + 1);
    await app.press(`id:sort-${keys[at % keys.length]}`);
    await app.waitUntil(() => marks === at + 1);
  }
  await app.waitUntil(() => finished);
  expect(marks).toBe(total);
});

test("parity", () => {
  console.log(`parity ${done} of ${done + TODO.length}`);
  if (Launch.parityStrict()) expect(TODO).toEqual([]);
});
