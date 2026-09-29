// From lib/database/daos/entries_dao.dart (The Men's Diary v1.4.0), shown unmodified.

import 'package:drift/drift.dart';

import '../app_database.dart';
import '../tables/entries_table.dart';

part 'entries_dao.g.dart';

@DriftAccessor(tables: [EntriesTable])
class EntriesDao extends DatabaseAccessor<AppDatabase>
    with _$EntriesDaoMixin {
  EntriesDao(super.db);

  // ---------------------------------------------------------------------------
  // Read
  // ---------------------------------------------------------------------------

  /// Live stream of all non-deleted entries for [uid], newest first.
  Stream<List<EntryRow>> watchUserEntries(String uid) {
    return (select(entriesTable)
          ..where((t) =>
              t.uid.equals(uid) & t.syncStatus.isNotValue('pending_delete'))
          ..orderBy([(t) => OrderingTerm.desc(t.date)]))
        .watch();
  }

  /// One-shot read of all non-deleted entries for [uid]. Used by stats cache recompute.
  Future<List<EntryRow>> getUserEntries(String uid) =>
      (select(entriesTable)
            ..where((t) =>
                t.uid.equals(uid) & t.syncStatus.isNotValue('pending_delete')))
          .get();

  Future<EntryRow?> getById(String localId) =>
      (select(entriesTable)..where((t) => t.localId.equals(localId)))
          .getSingleOrNull();

  /// Count of all local entries (any syncStatus) for [uid].
  Future<int> countForUser(String uid) async {
    final countExpr = entriesTable.localId.count();
    final row = await (selectOnly(entriesTable)
          ..addColumns([countExpr])
          ..where(entriesTable.uid.equals(uid)))
        .getSingle();
    return row.read(countExpr) ?? 0;
  }

  /// IDs of all locally-synced entries for [uid] (used for orphan detection).
  Future<List<String>> getSyncedIdsForUser(String uid) async {
    final rows = await (select(entriesTable)
          ..where((t) => t.uid.equals(uid) & t.syncStatus.equals('synced')))
        .get();
    return rows.map((r) => r.localId).toList();
  }

  /// All entries that need to be pushed to Firestore.
  Future<List<EntryRow>> getPendingEntries(String uid) =>
      (select(entriesTable)
            ..where((t) =>
                t.uid.equals(uid) & t.syncStatus.isNotValue('synced')))
          .get();

  // ---------------------------------------------------------------------------
  // Write (local-first)
  // ---------------------------------------------------------------------------

  Future<void> insertEntry(EntriesTableCompanion entry) =>
      into(entriesTable).insert(entry, mode: InsertMode.insertOrReplace);

  Future<void> updateEntry(EntriesTableCompanion entry) =>
      (update(entriesTable)
            ..where((t) => t.localId.equals(entry.localId.value)))
          .write(entry);

  /// Soft-delete: marks the entry so the sync engine can delete it on Firestore.
  Future<void> markDeleted(String localId) =>
      (update(entriesTable)..where((t) => t.localId.equals(localId))).write(
        const EntriesTableCompanion(syncStatus: Value('pending_delete')),
      );

  // ---------------------------------------------------------------------------
  // Sync helpers
  // ---------------------------------------------------------------------------

  /// Merge a batch of Firestore entries into the local DB.
  /// - Missing locally → insert as synced.
  /// - Synced locally + Firestore is newer or same age → update.
  /// - Pending locally → skip (local wins).
  Future<void> upsertFromFirestore(List<EntriesTableCompanion> rows) async {
    for (final remote in rows) {
      final existing = await getById(remote.localId.value);
      if (existing == null) {
        await into(entriesTable)
            .insert(remote.copyWith(syncStatus: const Value('synced')));
      } else if (existing.syncStatus == 'synced') {
        if (remote.updatedAt.value >= existing.updatedAt) {
          await (update(entriesTable)
                ..where((t) => t.localId.equals(existing.localId)))
              .write(remote.copyWith(syncStatus: const Value('synced')));
        }
      }
      // pending_* rows: local wins — do nothing
    }
  }

  /// Remove local synced entries whose IDs are no longer in Firestore
  /// (deleted on another device).
  Future<void> deleteOrphans(String uid, Set<String> firestoreIds) async {
    final synced = await getSyncedIdsForUser(uid);
    final orphans = synced.where((id) => !firestoreIds.contains(id)).toList();
    if (orphans.isEmpty) return;
    await (delete(entriesTable)..where((t) => t.localId.isIn(orphans))).go();
  }

  /// Mark a single entry as fully synced with Firestore.
  Future<void> markSynced(String localId) =>
      (update(entriesTable)..where((t) => t.localId.equals(localId))).write(
        const EntriesTableCompanion(syncStatus: Value('synced')),
      );

  /// Hard-delete a pending_delete entry after it has been removed from Firestore.
  Future<void> hardDelete(String localId) =>
      (delete(entriesTable)..where((t) => t.localId.equals(localId))).go();
}
