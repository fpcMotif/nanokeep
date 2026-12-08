import * as Schema from "effect/Schema"

export const RemovalItem = Schema.Struct({ path: Schema.String, forever: Schema.Boolean, bytes: Schema.Number })

export const Worktree = Schema.Struct({ repo: Schema.String, path: Schema.String, bytes: Schema.Number })

export const RemovalRequest = Schema.Struct({ id: Schema.Number, items: Schema.Array(RemovalItem), worktrees: Schema.Array(Worktree) })
export type RemovalRequest = typeof RemovalRequest.Type

export const RemovalOutcome = Schema.Struct({ id: Schema.Number, moved: Schema.Number, deleted: Schema.Number, failed: Schema.Number })
export type RemovalOutcome = typeof RemovalOutcome.Type

export const QuitRequest = Schema.Struct({ id: Schema.Number, pid: Schema.Number, name: Schema.String, force: Schema.Boolean })
export type QuitRequest = typeof QuitRequest.Type

export const QuitOutcome = Schema.Struct({ id: Schema.Number, ok: Schema.Boolean, message: Schema.String })
