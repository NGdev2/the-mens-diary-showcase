// Excerpt from lib/services/sync_service.dart (The Men's Diary v1.4.0).
// Trimmed for the showcase: the full service also syncs suggestions,
// favorites, bookmarks, purchases and pre-fetches daily content.

import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';

import '../database/app_database.dart';
import '../models/diary_entry.dart';
import 'diary_service.dart';

/// Thrown by [SyncService._claimNickname] when another user already holds the
/// requested nickname in the `usernames` collection.
class NicknameTakenException implements Exception {}

/// Keeps the local Drift database in sync with Firestore.
///
/// Writes always go to local DB first (instant). This service pushes pending
/// local changes to Firestore and pulls remote changes when the device is online.
class SyncService {
  SyncService(this._db);

  final AppDatabase _db;
  StreamSubscription<List<ConnectivityResult>>? _connectivitySub;
  StreamSubscription<User?>? _authSub;
  bool _syncing = false;

  static const String _notesCollection = 'notes';

  // ---------------------------------------------------------------------------
  // Lifecycle
  // ---------------------------------------------------------------------------

  /// Call once after the app has initialised Firebase and the local DB.
  Future<void> start() async {
    // Trigger initial migration + sync when auth session is ready.
    // authStateChanges() fires immediately if the user is already signed in
    // (app restart), or when login completes (new device / fresh install).
    _authSub = FirebaseAuth.instance.authStateChanges().listen((user) async {
      if (user == null) return;
      await _initialMigrationIfNeeded();
      unawaited(_syncIfOnline());
    });

    // Re-sync whenever connectivity is restored.
    _connectivitySub = Connectivity()
        .onConnectivityChanged
        .listen((results) async {
      final online = results.any((r) => r != ConnectivityResult.none);
      if (online) await _syncIfOnline();
    });
  }

  void dispose() {
    _authSub?.cancel();
    _connectivitySub?.cancel();
  }

  // ---------------------------------------------------------------------------
  // Sync orchestration
  // ---------------------------------------------------------------------------

  Future<void> _syncIfOnline() async {
    final results = await Connectivity().checkConnectivity();
    final online = results.any((r) => r != ConnectivityResult.none);
    if (!online) return;
    if (_syncing) return;
    _syncing = true;
    try {
      await _pushPending();
      // Pull entries and profile in parallel — profile (avatar, banner)
      // should not wait for potentially hundreds of entries to sync first.
      await Future.wait([
        _pullRemote(),
        _pushProfile().then((_) => _pullProfile()),
      ]);
      // Recompute stats cache once after all entries are in — avoids
      // re-running O(n log n) streak calculation on every batch insert.
      final statsUid = FirebaseAuth.instance.currentUser?.uid;
      if (statsUid != null) await DiaryService.recomputeStatsCache(statsUid);
      // ... suggestions, favorites, bookmarks, daily content, purchases
    } catch (e) {
      debugPrint('[SyncService] sync error: $e');
    } finally {
      _syncing = false;
    }
  }

  /// Public trigger — called immediately after a local write when online.
  Future<void> triggerSync() => _syncIfOnline();

  // ---------------------------------------------------------------------------
  // Push: local pending → Firestore
  // ---------------------------------------------------------------------------

  Future<void> _pushPending() async {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) return;

    final pending = await _db.entriesDao.getPendingEntries(user.uid);

    for (final row in pending) {
      try {
        if (row.syncStatus == 'pending_delete') {
          await FirebaseFirestore.instance
              .collection(_notesCollection)
              .doc(row.localId)
              .delete();
          await _db.entriesDao.hardDelete(row.localId);
        } else {
          // pending_create or pending_update
          final entry = DiaryEntry.fromLocal(row);
          await FirebaseFirestore.instance
              .collection(_notesCollection)
              .doc(row.localId)
              .set(entry.toFirestore(), SetOptions(merge: true));
          await _db.entriesDao.markSynced(row.localId);
        }
      } catch (e) {
        debugPrint('[SyncService] push failed for ${row.localId}: $e');
        // Leave as pending — will retry on next sync.
      }
    }
  }

  // ---------------------------------------------------------------------------
  // Pull: Firestore → local
  // ---------------------------------------------------------------------------

  Future<void> _pullRemote() async {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) return;

    try {
      final snapshot = await FirebaseFirestore.instance
          .collection(_notesCollection)
          .where('uid', isEqualTo: user.uid)
          .get();

      final firestoreIds = snapshot.docs.map((d) => d.id).toSet();

      // Upsert all Firestore entries into local DB.
      final companions = snapshot.docs
          .map((doc) => DiaryEntry.fromFirestore(doc).toLocal(syncStatus: 'synced'))
          .toList();
      await _db.entriesDao.upsertFromFirestore(companions);

      // Remove local synced entries that no longer exist in Firestore
      // (deleted on another device).
      await _db.entriesDao.deleteOrphans(user.uid, firestoreIds);
    } catch (e) {
      debugPrint('[SyncService] pull failed: $e');
    }
  }

  // ---------------------------------------------------------------------------
  // Nickname uniqueness
  // ---------------------------------------------------------------------------

  /// Atomically claims [nickname] in Firestore's `usernames/` collection.
  /// Throws [NicknameTakenException] if another user holds the name.
  Future<void> _claimNickname({
    required String uid,
    required String nickname,
    required String nicknameKey,
    String? oldNicknameKey,
  }) async {
    final claimRef = FirebaseFirestore.instance
        .collection('usernames')
        .doc(nicknameKey);
    final userRef =
        FirebaseFirestore.instance.collection('users').doc(uid);

    await FirebaseFirestore.instance.runTransaction((transaction) async {
      final claimSnap = await transaction.get(claimRef);
      if (claimSnap.exists && claimSnap.data()?['uid'] != uid) {
        throw NicknameTakenException();
      }
      transaction.set(claimRef, {'uid': uid});
      if (oldNicknameKey != null &&
          oldNicknameKey.isNotEmpty &&
          oldNicknameKey != nicknameKey) {
        transaction.delete(
            FirebaseFirestore.instance.collection('usernames').doc(oldNicknameKey));
      }
      transaction.set(
          userRef,
          {'nickname': nickname, 'nicknameKey': nicknameKey},
          SetOptions(merge: true));
    });
  }

  // ... _initialMigrationIfNeeded, _pushProfile, _pullProfile and the other
  // sync steps are omitted from this excerpt.
}
