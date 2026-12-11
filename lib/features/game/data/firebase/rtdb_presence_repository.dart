import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_database/firebase_database.dart';
import 'package:tokingo/core/types/ids.dart';
import 'package:tokingo/features/game/domain/repositories/game_repository.dart';

/// RTDB `presence/{gameId}/{uid}` with `onDisconnect` (09d). Keyed by the
/// writer's uid: a player cannot squat the host's node, since watchers read
/// only the node of the game's real host.
final class RtdbPresenceRepository implements PresenceRepository {
  RtdbPresenceRepository(this._db, this._auth);

  final FirebaseDatabase _db;
  final FirebaseAuth _auth;

  DatabaseReference _ref(GameId id, String uid) =>
      _db.ref('presence/${id.value}/$uid');

  @override
  Future<void> announceHost(GameId id) async {
    final uid = _auth.currentUser?.uid;
    if (uid == null) return;
    final ref = _ref(id, uid);
    await ref.onDisconnect().set({
      'online': false,
      'lastSeen': ServerValue.timestamp,
    });
    await ref.set({'online': true, 'lastSeen': ServerValue.timestamp});
  }

  @override
  Stream<bool> watchHostOnline(GameId id, UserId hostUid) =>
      _ref(id, hostUid.value).onValue.map((e) {
        final v = e.snapshot.value;
        return v is Map && v['online'] == true;
      });
}
