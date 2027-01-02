import { keymap, Text, View, type JSX } from "nsh";
import { Button, DataTable, Input, TitleBar, Toggle, ToggleGroup, type DataTableColumn } from "nsh/base";
import type { Row, SortKey } from "nanokeep-native";
import { SHOWS, type Processes } from "./store";

export const COLUMNS: (DataTableColumn & { key: SortKey })[] = [
  { key: "name", title: "Name", width: 240, grow: 1 },
  { key: "cpu", title: "% CPU", width: 72, align: "end" },
  { key: "memory", title: "Memory", width: 92, align: "end" },
  { key: "threads", title: "Threads", width: 72, align: "end" },
  { key: "disk", title: "Disk", width: 92, align: "end" },
  { key: "time", title: "CPU Time", width: 92, align: "end" },
  { key: "pid", title: "PID", width: 68, align: "end" },
  { key: "user", title: "User", width: 104 },
];

export interface Hooks {
  headerRef?: (key: SortKey, node: unknown) => void;
  onSorted?: () => void;
}

function Header(props: { processes: Processes; onSearchRef: (node: { focus: () => void }) => void }) {
  const p = props.processes;
  const counts = () => {
    const { shown, groups, total } = p.listing();
    return `${shown} shown in ${groups} groups · ${total} in all`;
  };
  return (
    <TitleBar class="h-[60px] shrink-0 flex-row items-center gap-3 bg-panel pl-[88px] pr-5">
      <View class="min-w-0 flex-1 gap-0.5">
        <Text class="text-[15px] font-bold text-foreground">Processes</Text>
        <Text testID="counts" class="text-[11px] text-muted-foreground">
          {counts()}
        </Text>
      </View>
      <Input
        ref={(node) => props.onSearchRef(node)}
        testID="search"
        accessibilityLabel="Search"
        placeholder="Search"
        value={p.query()}
        onChange={({ value }) => p.query.set(value)}
        class="h-7 w-[180px] rounded-(--radius) border border-input bg-background px-2 text-[12px] text-foreground placeholder:text-muted-foreground"
      />
      <ToggleGroup class="flex-row">
        <Each of={SHOWS}>
          {(item) => (
            <Toggle
              testID={`show-${item().key}`}
              pressed={p.show() === item().key}
              accessibilityLabel={item().label}
              onChange={({ pressed }) => pressed && p.show.set(item().key)}
              class="group h-7 justify-center border border-border px-3 aria-pressed:bg-badge"
            >
              <Text class="text-[12px] text-muted-foreground group-aria-pressed:text-foreground">{item().label}</Text>
            </Toggle>
          )}
        </Each>
      </ToggleGroup>
    </TitleBar>
  );
}

function NameCell(props: { processes: Processes; row: () => Row | undefined }) {
  const row = props.row;
  const label = () => (row()?.member ? `member-${row()?.pid}` : `name-${row()?.name}`);
  return (
    <View class={`min-w-0 flex-1 flex-row items-center gap-1.5 ${row()?.member ? "pl-5" : ""}`}>
      <View class="w-4 items-center">
        <If when={row()?.expandable}>
          <Button
            testID={`toggle-${row()?.name}`}
            accessibilityLabel={`Show the processes in ${row()?.name}`}
            onPress={() => {
              const id = row()?.id;
              if (id !== undefined) props.processes.toggle(id);
            }}
            class="h-5 w-4 items-center justify-center"
          >
            <Text class="text-[10px] text-muted-foreground">{row()?.expanded ? "▾" : "▸"}</Text>
          </Button>
        </If>
      </View>
      <Text testID={label()} class={`truncate text-[12px] ${row()?.mine ? "text-foreground" : "text-muted-foreground"}`}>
        {row()?.name ?? ""}
      </Text>
      <If when={(row()?.count ?? 0) > 1}>
        <View class="rounded bg-badge px-1">
          <Text class="text-[10px] text-muted-foreground">{row()?.count}</Text>
        </View>
      </If>
    </View>
  );
}

function tint(row: Row | undefined, key: SortKey) {
  if (key === "memory" && row?.heavy) return "text-warning";
  if (key === "disk" || key === "pid" || key === "user") return "text-muted-foreground";
  return "text-foreground";
}

export function ProcessesPage(props: { processes: Processes; hooks?: Hooks }): JSX.Element {
  const p = props.processes;
  const hooks = props.hooks ?? {};
  let search: { focus: () => void } | undefined;
  keymap.bind({
    "mod+f": () => search?.focus(),
    escape: () => p.query.set(""),
  });
  const rows = () => p.listing().rows;
  return (
    <View class="flex-1 bg-background">
      <Header processes={p} onSearchRef={(node) => (search = node)} />
      <DataTable
        testID="processes"
        accessibilityLabel="Processes"
        class="min-h-0 flex-1"
        columns={COLUMNS}
        data={rows()}
        rowHeight={26}
        headerHeight={26}
        stripe
        rowSelectable={false}
        columnSelectable={false}
        resizableColumns={false}
        movableColumns={false}
        classes={{ rowOdd: "bg-stripe", headerCell: "px-2 border-b border-border", cell: "px-2" }}
        empty={
          <View class="flex-1 items-center justify-center">
            <Text class="text-[12px] text-muted-foreground">
              {p.listing().total === 0 ? "Reading processes" : "No processes match"}
            </Text>
          </View>
        }
        renderHeaderCell={(cell) => {
          const column = COLUMNS[cell.column]!;
          return (
            <Button
              ref={(node) => hooks.headerRef?.(column.key, node)}
              testID={`sort-${column.key}`}
              accessibilityLabel={column.title}
              onPress={() => {
                p.sortBy(column.key);
                hooks.onSorted?.();
              }}
              class={`flex-1 flex-row items-center ${column.align === "end" ? "justify-end" : "justify-start"}`}
            >
              <Text
                testID={`title-${column.key}`}
                class={`truncate text-[11px] ${p.sort() === column.key ? "text-foreground" : "text-muted-foreground"}`}
              >
                {`${column.title}${p.arrow(column.key)}`}
              </Text>
            </Button>
          );
        }}
        renderCell={(cell) => {
          const row = () => rows()[cell.row];
          const column = COLUMNS[cell.column]!;
          if (column.key === "name") return <NameCell processes={p} row={row} />;
          return (
            <Text
              testID={`${column.key}-${row()?.member ? row()?.pid : row()?.name}`}
              class={`truncate flex-1 text-[11.5px] ${column.align === "end" ? "text-right" : "text-left"} ${tint(row(), column.key)}`}
            >
              {cell.text}
            </Text>
          );
        }}
      />
      <View class="h-7 shrink-0 justify-center border-t border-border px-5">
        <Text testID="footer" class="text-[11px] text-muted-foreground">
          {`${p.listing().shown} of ${p.listing().total} processes`}
        </Text>
      </View>
    </View>
  );
}
