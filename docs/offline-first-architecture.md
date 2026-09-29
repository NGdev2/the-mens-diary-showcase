# Offline-first architecture

A diary should work anywhere: on a train, in a cabin, in airplane mode at night.
The first versions wrote entries straight to Firestore, so any network hiccup meant a spinner or a failed save.
Since v1.2.0 the app is local-first: every write goes to a local SQLite database (Drift) and succeeds instantly, and a background `SyncService` replicates changes to Cloud Firestore when the device is online.

## Core principle

> Local writes are always allowed. The server only validates what touches shared state.

| Data | Local write | Server authority |
|---|---|---|
| Diary entries, avatar, banner, settings | instant | none (private data, pure replication) |
| Nickname | `pending_check` | global uniqueness, atomic Firestore transaction |
| Word suggestion | `pending_submit` | must not already exist in the emotion dictionary |
| Quote suggestion | `pending_submit` | reviewed manually by a curator |

## Write flow

```
User action (save entry, pick avatar, favorite a quote…)
    │
    ▼
DiaryService.*Local()            instant Drift write, never fails
    │
    ▼
UI updates immediately           Riverpod StreamProviders watch Drift
    │
    ▼
syncService.triggerSync()        fire-and-forget, no-op if offline or already syncing
    │
    ▼
Firestore write in background    the user never waits
```

No loading spinners for writes. From the user's point of view, a save never fails.

## Sync state

Every syncable row carries a `syncStatus` column:

- entries: `synced` · `pending_create` · `pending_update` · `pending_delete` (soft delete, hard-deleted after the remote delete succeeds)
- profile: `synced` · `pending`
- suggestions: `pending_submit` · `submitted` · `failed`
- favorite and bookmark toggles: one action row per item, so rapid add → remove → add collapses to a single pending action

## Sync cycle

Triggered after local writes, when the auth session becomes available, and whenever connectivity comes back.

1. Push pending entries
2. Pull remote entries and push/pull the profile **in parallel**, so the avatar and banner don't wait for hundreds of entries
3. Recompute the cached stats (entry count, current and best streak) once per sync
4. Push suggestions, sync favorites and bookmarks, pre-fetch today's word and quote, push purchase records

Each step has its own error handling: a failure in one step leaves its rows pending for the next cycle and doesn't abort the others.
A `_syncing` flag prevents concurrent cycles.

## Conflict resolution

- **Entries and profile:** last-write-wins on `updatedAt`, but a row with local pending changes is never overwritten: local wins until it has been pushed.
- **Deleted on another device:** after a pull, local `synced` rows missing from Firestore are removed.
- **Nicknames:** claimed in a Firestore transaction on `usernames/{key}`. Two simultaneous claims are serialized; exactly one wins, the other is reverted locally to the last verified nickname.
- **Favorites across devices:** `(remote ∪ pendingAdds) − pendingRemoves`.

## Local database

Drift on top of `sqlite3_flutter_libs`, 12 schema versions with migrations so far.
Tables cover entries, the user profile, suggestion queues, favorite and bookmark actions, cached quotes and words, word/quote-of-the-day caches, and purchase records.

## Edge cases handled

| Case | Behaviour |
|---|---|
| First install while offline | Entries can be written immediately and sync on first reconnect |
| Login on a new device | The auth-state listener seeds the local DB from Firestore before the UI needs it |
| Sync interrupted mid-cycle | Pending rows stay pending and retry next cycle |
| Purchase delivered before sign-in | Not acknowledged, so Google Play re-delivers it on next launch |
| Features that need the network | Clear "No internet connection" message instead of a raw Firestore error |

Code: [`code-samples/sync_service_excerpt.dart`](../code-samples/sync_service_excerpt.dart), [`code-samples/entries_dao.dart`](../code-samples/entries_dao.dart).
