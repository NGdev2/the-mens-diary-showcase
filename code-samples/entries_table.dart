// From lib/database/tables/entries_table.dart (The Men's Diary v1.4.0), shown unmodified.

import 'package:drift/drift.dart';

@DataClassName('EntryRow')
class EntriesTable extends Table {
  /// UUID generated on device. Used as the Firestore doc ID too — one ID everywhere.
  TextColumn get localId => text()();

  /// Firebase Auth user UID.
  TextColumn get uid => text()();

  TextColumn get userEmail => text()();
  TextColumn get title => text()();

  /// Named 'text' in the DB to match the Firestore field name.
  TextColumn get body => text().named('text')();

  TextColumn get mood => text()();

  /// Entry date as epoch milliseconds.
  IntColumn get date => integer()();

  /// Last-modified timestamp as epoch milliseconds. Used for conflict resolution.
  IntColumn get updatedAt => integer()();

  /// Sync state: 'synced' | 'pending_create' | 'pending_update' | 'pending_delete'
  TextColumn get syncStatus =>
      text().withDefault(const Constant('pending_create'))();

  @override
  Set<Column> get primaryKey => {localId};
}
