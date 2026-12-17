// maxPerPlayer = 1 chain: each player ends holding at most one prize, a
// released prize is raffled (tied players first, else every participant,
// holders included) and the chain terminates without losing prizes.
import 'package:flutter_test/flutter_test.dart';
import 'package:tokingo/core/types/ids.dart';
import 'package:tokingo/features/game/domain/entities/bingo_card.dart';
import 'package:tokingo/features/game/domain/entities/claim.dart';
import 'package:tokingo/features/game/domain/entities/game.dart';
import 'package:tokingo/features/game/domain/entities/prize.dart';
import 'package:tokingo/features/game/domain/services/services.dart';
import 'package:tokingo/features/game/domain/usecases/usecases.dart';
import 'package:tokingo/features/game/presentation/host/host_panel_controller.dart';

import 'game_fakes.dart';

const _a = UserId('a'), _b = UserId('b'), _c = UserId('c');
const _c1 = UserId('c1'), _d1 = UserId('d1');
const _hor = PrizeId('p1'), _ver = PrizeId('p2'), _full = PrizeId('p3');
const _und = PrizeId('pu');

/// Repo that actually stores winners, claims and raffles.
class _StatefulRepo extends FakeRepo {
  _StatefulRepo(super.g, this.uids);

  final List<UserId> uids;
  int finishCalls = 0;

  void _emitGame() => games.add(game);

  @override
  Stream<List<Player>> watchPlayers(GameId id) => Stream.value([
    for (final u in uids)
      Player(uid: u, displayName: u.value, joinedAt: DateTime.utc(2026)),
  ]);

  @override
  Future<void> updateClaim(GameId id, Claim claim) async {
    updated.add(claim);
    emitClaims([for (final c in claims) c.id == claim.id ? claim : c]);
  }

  @override
  Future<void> chooseClaim(
    GameId id,
    ClaimId claimId,
    ClaimChoice? choice, {
    PrizeId? releasePrizeId,
  }) async {
    emitClaims([
      for (final c in claims)
        c.id == claimId
            ? c.copyWith(choice: choice, releasePrizeId: releasePrizeId)
            : c,
    ]);
  }

  @override
  Future<void> confirmPrize(GameId id, {required List<Winner> winners}) async {
    game = game.copyWith(winners: [...game.winners, ...winners]);
    _emitGame();
  }

  @override
  Future<void> awardPrize(GameId id, {required List<Winner> winners}) async {
    game = game.copyWith(winners: [...game.winners, ...winners]);
    _emitGame();
  }

  @override
  Future<void> setWinners(GameId id, List<Winner> winners) async {
    game = game.copyWith(winners: winners);
    _emitGame();
  }

  @override
  Future<void> setRaffle(GameId id, Raffle? raffle) async {
    game = game.copyWith(raffle: raffle);
    _emitGame();
  }

  @override
  Future<void> setFinalRaffle(GameId id, List<PrizeId> prizes) async {
    game = game.copyWith(finalRaffle: prizes);
    _emitGame();
  }

  @override
  Future<void> finish(
    GameId id, {
    required GameStatus status,
    required String drawSeed,
    required List<Winner> endOfGameWinners,
  }) async {
    finishCalls++;
    game = game.copyWith(
      status: status,
      drawSeed: drawSeed, // as the real repo: no "reveal" call after it
      winners: [...game.winners, ...endOfGameWinners],
    );
    _emitGame();
  }
}

Game _game(
  List<Winner> winners, {
  int draws = 23,
  TieBreakRule tieBreak = TieBreakRule.draw,
  List<Prize>? prizes,
  List<Prize>? endOfGamePrizes,
}) => runningGame(winners: winners, draws: draws).copyWith(
  prizes:
      prizes ??
      const [
        Prize(id: _hor, label: 'H', pattern: PatternKind.horizontal, order: 1),
        Prize(id: _ver, label: 'V', pattern: PatternKind.vertical, order: 2),
        Prize(id: _full, label: 'Cheia', pattern: PatternKind.full, order: 3),
      ],
  endOfGamePrizes:
      endOfGamePrizes ??
      const [Prize(id: _und, label: 'Azarão', pattern: PatternKind.underdog)],
  prizePolicy: const PrizePolicy(),
  settings: GameSettings(tieBreak: tieBreak),
);

Claim _fullClaim(UserId uid) => Claim(
  id: const ClaimId('full-a'),
  uid: uid,
  prizeId: _full,
  drawIndex: 23,
  createdAt: DateTime.utc(2026),
);

Future<(HostPanelController, _StatefulRepo)> _setup(
  List<Winner> winners,
  List<UserId> uids, {
  int draws = 23,
  TieBreakRule tieBreak = TieBreakRule.draw,
  List<Prize>? prizes,
  List<Prize>? endOfGamePrizes,
}) async {
  final repo = _StatefulRepo(
    _game(
      winners,
      draws: draws,
      tieBreak: tieBreak,
      prizes: prizes,
      endOfGamePrizes: endOfGamePrizes,
    ),
    uids,
  )..claims = [_fullClaim(_a)];
  final secrets = FakeSecrets();
  const seq = DrawSequence();
  final end = EndGame(
    repo,
    secrets,
    seq,
    const UnderdogCalculator(),
    const TieBreaker(),
  );
  final h = HostPanelController(
    code: const RoomCode('K7QP'),
    repository: repo,
    trackUnderdog: false,
    drawNext: DrawNext(repo, secrets, seq),
    verifyClaim: VerifyClaim(
      repo,
      const BingoVerifier(),
      const CardGenerator(),
    ),
    resolveClaim: ResolveClaim(repo),
    resolveTie: ResolveTie(secrets, seq, const TieBreaker()),
    confirmPrize: ConfirmPrize(repo, end),
    endGame: end,
  );
  // Card contents are irrelevant: the BINGO is taken as valid.
  h.results[const ClaimId('full-a')] = const ClaimResult(
    verdict: ClaimVerdict.valid,
  );
  h.tieWindow = Duration.zero;
  await h.start();
  await pumpEventQueue(times: 50);
  return (h, repo);
}

Winner _w(PrizeId p, UserId u) => Winner(prizeId: p, uid: u, drawIndex: 10);

Map<UserId, List<PrizeId>> _holdings(Game g) {
  final out = <UserId, List<PrizeId>>{};
  for (final w in g.winners) {
    (out[w.uid] ??= []).add(w.prizeId);
  }
  return out;
}

void _expectInvariant(Game g) {
  // Prizes won in the final draw do not count toward the limit.
  for (final uid in {for (final w in g.winners) w.uid}) {
    final kept = [
      for (final w in g.winners)
        if (w.uid == uid && !(w.raffled && g.finalRaffle.contains(w.prizeId)))
          w.prizeId,
    ];
    expect(kept.length, lessThanOrEqualTo(1), reason: '${uid.value}: $kept');
  }
  final ids = [for (final w in g.winners) w.prizeId];
  expect(ids.toSet().length, ids.length, reason: 'duplicated prize: $ids');
}

/// Runs the chain: answers each choice with [answer], runs each raffle.
/// Returns the list of events (for the report) or fails on a hang.
Future<List<String>> _drive(
  HostPanelController h,
  _StatefulRepo repo,
  PrizeId Function(Claim c, Game g) answer, {
  int maxSteps = 30,
}) async {
  final log = <String>[];
  for (var i = 0; i < maxSteps; i++) {
    await pumpEventQueue(times: 50);
    final g = repo.game;
    final waiting = repo.claims.where(
      (c) => c.status == ClaimStatus.awaitingChoice && !c.answered,
    );
    if (waiting.isNotEmpty) {
      final c = waiting.first;
      final rel = answer(c, g);
      log.add('${c.uid.value} releases ${rel.value}');
      await repo.chooseClaim(g.id, c.id, null, releasePrizeId: rel);
      continue;
    }
    if (g.raffle case final r? when r.winner == null) {
      final ok = await h.runRaffle();
      await pumpEventQueue(times: 50);
      log.add(
        'raffle ${r.prizeId.value} among '
        '${r.candidates.map((u) => u.value).toList()} -> '
        '${repo.game.raffle?.winner?.value} (ok=$ok)',
      );
      continue;
    }
    return log;
  }
  fail('chain did not terminate: $log');
}

void main() {
  _forgedRelease();
  _holderWinsRaffle();
  _verifierGaveUp();
  _releasedAfterLastBall();
  _lateSameBallClaim();
  _morePrizesThanPlayers();
  _endEarlyDraws();
  _sameBallTies();
  _noDuplicateWinner();
  _reportFixes();
  test(
    '(a) A keeps Cartela cheia: Vertical leaves the game for the final draw',
    () async {
      final (h, repo) = await _setup([_w(_ver, _a)], [_a, _b, _c]);
      expect(await h.confirmSingle(_fullClaim(_a)), isTrue);
      await pumpEventQueue(times: 50);
      expect(repo.claims.single.status, ClaimStatus.awaitingChoice);
      final log = await _drive(h, repo, (c, g) => _ver);
      final g = repo.game;
      _expectInvariant(g);
      expect(_holdings(g)[_a], [_full], reason: '$log');
      expect(g.finalRaffle, [_ver]);
      expect(g.winnersOf(_ver), isEmpty);
      // Out of play while Horizontal is still open: no draw yet.
      expect(g.openPrizes.map((p) => p.id), [_hor]);
      expect(g.raffle, isNull);
      expect(g.status, GameStatus.running);
    },
  );

  test('(b) final draw: among everyone, the one who gave it up included; '
      'the winner keeps it with no choice', () async {
    final (h, repo) = await _setup([_w(_ver, _a), _w(_hor, _c)], [_a, _b, _c]);
    await h.confirmSingle(_fullClaim(_a));
    final log = await _drive(h, repo, (c, g) => _ver);
    final g = repo.game;
    _expectInvariant(g);
    expect(
      log.where((l) => l.startsWith('raffle')).single,
      startsWith('raffle p2 among [a, b, c]'),
      reason: '$log',
    );
    expect(log.where((l) => l.contains('releases')), ['a releases p2']);
    expect(g.winnersOf(_ver).single.raffled, isTrue);
    expect(g.status, GameStatus.finished, reason: '$log');
    expect(repo.finishCalls, 1);
  });

  test(
    '(c) every prize given up goes to the final list, drawn one by one',
    () async {
      final (h, repo) = await _setup(const [], [_a, _b, _c]);
      // H and V were given up earlier; Cheia is the last prize in play.
      repo.game = repo.game.copyWith(finalRaffle: const [_hor, _ver]);
      await h.confirmSingle(_fullClaim(_a));
      final log = await _drive(h, repo, (c, g) => fail('nobody chooses: $c'));
      final g = repo.game;
      final draws = log.where((l) => l.startsWith('raffle')).toList();
      expect(draws, hasLength(2), reason: '$log');
      expect(draws[0], startsWith('raffle p1 among [a, b, c]'));
      expect(draws[1], startsWith('raffle p2 among [a, b, c]'));
      expect(g.winnersOf(_hor), hasLength(1));
      expect(g.winnersOf(_ver), hasLength(1));
      expect(repo.finishCalls, 1);
    },
  );

  test('(d) ending the game while a choice is pending is blocked', () async {
    final (h, repo) = await _setup([_w(_ver, _a)], [_a, _b, _c]);
    await h.confirmSingle(_fullClaim(_a));
    await pumpEventQueue(times: 50);
    expect(repo.claims.single.status, ClaimStatus.awaitingChoice);
    expect(await h.endEarly(), isFalse);
    expect(repo.finishCalls, 0);
    expect(repo.game.status, GameStatus.running);
    // After answering the chain completes and the game can end.
    await _drive(h, repo, (c, g) => _ver);
    _expectInvariant(repo.game);
    expect(h.endBlockedReason == null || h.isFinished, isTrue);
  });
}

void _forgedRelease() {
  test('(e) a forged release of a prize not held keeps the old one', () async {
    final (h, repo) = await _setup([_w(_ver, _a)], [_a, _b]);
    await h.confirmSingle(_fullClaim(_a));
    final log = await _drive(h, repo, (c, g) => _hor); // A never held H
    final g = repo.game;
    _expectInvariant(g);
    expect(_holdings(g)[_a], [_ver], reason: '$log');
  });
}

void _verifierGaveUp() {
  test('(f) verifier: a prize given up earlier cannot be claimed back', () {
    final before = Claim(
      id: const ClaimId('x1'),
      uid: _a,
      prizeId: _full,
      drawIndex: 5,
      status: ClaimStatus.confirmed,
      releasePrizeId: _hor,
      createdAt: DateTime.utc(2026),
    );
    final again = Claim(
      id: const ClaimId('x2'),
      uid: _a,
      prizeId: _hor,
      drawIndex: 7,
      createdAt: DateTime.utc(2026),
    );
    final g = _game(const []);
    final card = BingoCard(
      owner: _a,
      cells: List.filled(g.template.rows * g.template.cols, null),
    );
    final r = const BingoVerifier().verify(
      game: g,
      claim: again,
      card: card,
      expectedCard: card,
      history: [before],
    );
    expect(r.verdict, ClaimVerdict.notEligible);
  });
}

void _holderWinsRaffle() {
  test(
    '(g) drawn in the final draw while holding a prize: keeps both',
    () async {
      // Both players already hold a prize: whoever is drawn holds two.
      final (h, repo) = await _setup([_w(_hor, _b), _w(_ver, _a)], [_a, _b]);
      await h.confirmSingle(_fullClaim(_a));
      final log = await _drive(h, repo, (c, g) {
        if (c.id == const ClaimId('full-a')) return _ver; // A keeps Cheia
        fail('the final draw winner is not asked: $c');
      });
      final g = repo.game;
      final winner = g.winnersOf(_ver).single.uid;
      expect(_holdings(g)[winner], hasLength(2), reason: '$log');
      expect(
        repo.claims.where((c) => c.status == ClaimStatus.awaitingChoice),
        isEmpty,
      );
      expect(repo.finishCalls, 1, reason: '$log');
    },
  );
}

void _releasedAfterLastBall() {
  test(
    '(h) given up after the last ball: final draw, then the game ends',
    () async {
      final (h, repo) = await _setup(
        [_w(_ver, _a), _w(_hor, _b)],
        [_a, _b, _c],
        draws: 75,
      );
      await h.confirmSingle(_fullClaim(_a));
      final log = await _drive(h, repo, (c, g) => _ver);
      _expectInvariant(repo.game);
      expect(
        log.any((l) => l.startsWith('raffle p2 among [a, b, c]')),
        isTrue,
        reason: '$log',
      );
      expect(repo.game.winnersOf(_ver), hasLength(1));
      expect(repo.finishCalls, 1, reason: 'game stuck: $log');
    },
  );
}

void _lateSameBallClaim() {
  test(
    '(i) a second BINGO confirmed for a won prize is not a 2nd winner',
    () async {
      // ASHL: Luiz and Luan bingo on ball 75; the host confirms one, then the
      // other arrives and is confirmed too.
      final (h, repo) = await _setup(const [], [_a, _b]);
      expect(await h.confirmSingle(_fullClaim(_a)), isTrue);
      await pumpEventQueue(times: 50);
      final late = Claim(
        id: const ClaimId('full-b'),
        uid: _b,
        prizeId: _full,
        drawIndex: 23,
        createdAt: DateTime.utc(2026),
      );
      final later = Claim(
        id: const ClaimId('full-b2'),
        uid: _b,
        prizeId: _full,
        drawIndex: 24,
        createdAt: DateTime.utc(2026),
      );
      repo.emitClaims([...repo.claims, late, later]);
      h.results[late.id] = const ClaimResult(verdict: ClaimVerdict.valid);
      h.results[later.id] = const ClaimResult(verdict: ClaimVerdict.valid);
      await pumpEventQueue(times: 50);
      await h.confirmSingle(late);
      await h.confirmSingle(later);
      await pumpEventQueue(times: 50);
      expect(repo.game.winnersOf(_full).map((w) => w.uid), [_a]);
      ClaimStatus st(String id) =>
          repo.claims.firstWhere((c) => c.id == ClaimId(id)).status;
      expect(st('full-b'), ClaimStatus.tied);
      expect(st('full-b2'), ClaimStatus.rejected);
    },
  );
}

Claim _cl(
  String id,
  UserId uid,
  PrizeId prize,
  int ball, {
  ClaimStatus status = ClaimStatus.pending,
  ClaimVerdict? verdict,
  bool tieOptIn = false,
  PrizeId? release,
}) => Claim(
  id: ClaimId(id),
  uid: uid,
  prizeId: prize,
  drawIndex: ball,
  status: status,
  verdict: verdict,
  tieOptIn: tieOptIn,
  releasePrizeId: release,
  createdAt: DateTime.utc(2026),
);

/// Cases from the 2YV6 audit report (relatorio-problemas-bingada).
void _reportFixes() {
  test('1.3 an old tied claim does not hide a new tie on a later ball', () {
    final tied = const BingoVerifier().tiedValidClaims([
      _cl(
        'old-b',
        _b,
        _hor,
        15,
        status: ClaimStatus.tied,
        verdict: ClaimVerdict.valid,
      ),
      _cl('c', _c1, _hor, 30, verdict: ClaimVerdict.valid),
      _cl('d', _d1, _hor, 30, verdict: ClaimVerdict.valid),
    ]);
    expect(tied.map((c) => c.uid).toSet(), {_c1, _d1});
  });

  test('1.6 BINGO calls the open prize the player did not give up', () {
    final g = _game(const []);
    // Marks complete both a row and a column (the whole card).
    final all = {for (var i = 0; i < 25; i++) i};
    expect(CallBingo.prizeFor(g, all), _hor);
    expect(CallBingo.prizeFor(g, all, gaveUp: {_hor}), _ver);
  });

  test('1.7a skipping a tie draw is not giving the prize up', () {
    final given = prizesGivenUp(_a, [
      _cl('skip', _a, _ver, 10, status: ClaimStatus.declined, tieOptIn: true),
      _cl('keep', _a, _full, 12, status: ClaimStatus.declined),
      _cl('swap', _a, _hor, 14, status: ClaimStatus.confirmed, release: _und),
    ]);
    expect(given, {_full, _und});
  });

  test('2.2 an invalid BINGO is refused without the host', () async {
    final (h, repo) = await _setup(const [], [_a, _b]);
    final bad = _cl('bad', _b, _hor, 23);
    repo.emitClaims([...repo.claims, bad]);
    h.results[bad.id] = const ClaimResult(verdict: ClaimVerdict.missed);
    h.notifyListeners();
    await pumpEventQueue(times: 50);
    final now = repo.claims.firstWhere((c) => c.id == bad.id);
    expect(now.status, ClaimStatus.rejected);
    expect(h.pendingClaims.map((c) => c.id), isNot(contains(bad.id)));
  });

  test(
    '1.5 a valid BINGO waits the tie window before it is confirmed',
    () async {
      final (h, repo) = await _setup(const [], [_a, _b]);
      h.tieWindow = const Duration(seconds: 6);
      final late = _cl('win-b', _b, _hor, 23);
      repo.emitClaims([...repo.claims, late]);
      await pumpEventQueue();
      h.results[late.id] = const ClaimResult(verdict: ClaimVerdict.valid);
      h.notifyListeners();
      expect(h.tieWindowLeft(late), greaterThan(Duration.zero));
      expect(await h.confirmSingle(late), isFalse);
      expect(repo.game.winnersOf(_hor), isEmpty);
    },
  );

  test('1.2 a BINGO on the same ball after the tie opened joins it', () async {
    final (h, repo) = await _setup(const [], [_a, _b, _c1]);
    final a = _cl('ta', _a, _hor, 23), b = _cl('tb', _b, _hor, 23);
    final c = _cl('tc', _c1, _hor, 23);
    // Verdicts first: the panel would otherwise verify them itself.
    for (final x in [a, b, c]) {
      h.results[x.id] = const ClaimResult(verdict: ClaimVerdict.valid);
    }
    repo.emitClaims([a, b]);
    await pumpEventQueue();
    final seed = h.tiedFor(a);
    repo.emitClaims([a, b, c]);
    await pumpEventQueue();
    expect(h.liveTie(seed).map((x) => x.uid).toSet(), {_a, _b, _c1});
  });

  test('1.4 fewest prizes: a holder who cannot win is not asked', () async {
    final (h, repo) = await _setup(
      [_w(_ver, _a)],
      [_a, _b, _c1],
      tieBreak: TieBreakRule.fewestPrizes,
    );
    final a = _cl('fa', _a, _hor, 23), b = _cl('fb', _b, _hor, 23);
    final c = _cl('fc', _c1, _hor, 23);
    repo.emitClaims([a, b, c]);
    for (final x in [a, b, c]) {
      h.results[x.id] = const ClaimResult(verdict: ClaimVerdict.valid);
    }
    await h.askTieOptIns([a, b, c]);
    await pumpEventQueue(times: 50);
    expect(
      repo.claims.where((x) => x.status == ClaimStatus.awaitingChoice),
      isEmpty,
    );
  });

  test('2.1 the host answers for a player who never answers', () async {
    final (h, repo) = await _setup([_w(_ver, _a)], [_a, _b]);
    expect(await h.confirmSingle(_fullClaim(_a)), isTrue);
    await pumpEventQueue(times: 50);
    final waiting = repo.claims.single;
    expect(waiting.status, ClaimStatus.awaitingChoice);
    expect(await h.answerForPlayer(waiting), isTrue);
    await pumpEventQueue(times: 50);
    // Keeps what they had; the game is no longer held.
    expect(_holdings(repo.game)[_a], [_ver]);
    expect(repo.claims.single.status, ClaimStatus.declined);
  });
}

void _morePrizesThanPlayers() {
  test('(j) 4 players, 5 prizes: the 5th is chosen away, then drawn among '
      'all 4 and the game ends', () async {
    const d = UserId('d');
    const diag = PrizeId('p4');
    const corners = PrizeId('p5');
    final (h, repo) = await _setup(
      [_w(_hor, _a), _w(_ver, _b), _w(diag, _c), _w(corners, d)],
      [_a, _b, _c, d],
      prizes: const [
        Prize(id: _hor, label: 'H', pattern: PatternKind.horizontal, order: 1),
        Prize(id: _ver, label: 'V', pattern: PatternKind.vertical, order: 2),
        Prize(id: diag, label: 'D', pattern: PatternKind.diagonal, order: 3),
        Prize(id: corners, label: 'C', pattern: PatternKind.corners, order: 4),
        Prize(id: _full, label: 'Cheia', pattern: PatternKind.full, order: 5),
      ],
      endOfGamePrizes: const [],
    );
    expect(await h.confirmSingle(_fullClaim(_a)), isTrue);
    final log = await _drive(h, repo, (c, g) => _full); // A keeps H
    final g = repo.game;
    expect(log.first, 'a releases p3');
    expect(
      log.where((l) => l.startsWith('raffle')).single,
      startsWith('raffle p3 among [a, b, c, d]'),
    );
    expect(g.winners, hasLength(5));
    expect(g.winnersOf(_full).single.raffled, isTrue);
    expect(repo.finishCalls, 1, reason: '$log');
  });
}

void _endEarlyDraws() {
  test(
    '(l) host ends early: the final draw still runs, then abandoned',
    () async {
      final (h, repo) = await _setup([_w(_ver, _a)], [_a, _b, _c]);
      await h.confirmSingle(_fullClaim(_a));
      await _drive(h, repo, (c, g) => _ver); // V goes to the final list
      expect(repo.game.openPrizes.map((p) => p.id), [_hor]);

      expect(await h.endEarly(), isTrue);
      await pumpEventQueue(times: 50);
      final r = repo.game.raffle!;
      expect(r.kind, RaffleKind.finalDraw);
      expect(r.prizeId, _ver);
      expect(r.candidates, [_a, _b, _c]);
      expect(repo.finishCalls, 0, reason: 'draw first');

      expect(await h.runRaffle(), isTrue);
      await pumpEventQueue(times: 50);
      expect(repo.game.winnersOf(_ver), hasLength(1));
      expect(repo.finishCalls, 1);
      expect(repo.game.status, GameStatus.abandoned);
    },
  );

  test('(m) host ends early with an empty list: ends at once', () async {
    final (h, repo) = await _setup(const [], [_a, _b]);
    repo.emitClaims(const []); // no BINGO waiting
    await pumpEventQueue(times: 50);
    expect(await h.endEarly(), isTrue);
    await pumpEventQueue(times: 50);
    expect(repo.game.raffle, isNull);
    expect(repo.game.status, GameStatus.abandoned);
  });
}

/// Same-ball ties on Cartela cheia (Daniel's rules, 2026-12-17). Diagonal
/// stays open so the final draw does not start and the list can be checked.
void _sameBallTies() {
  const diag = PrizeId('p4');
  const prizes = [
    Prize(id: _hor, label: 'H', pattern: PatternKind.horizontal, order: 1),
    Prize(id: _ver, label: 'V', pattern: PatternKind.vertical, order: 2),
    Prize(id: diag, label: 'D', pattern: PatternKind.diagonal, order: 3),
    Prize(id: _full, label: 'Cheia', pattern: PatternKind.full, order: 4),
  ];

  Claim cheia(UserId u) => Claim(
    id: ClaimId('cheia-${u.value}'),
    uid: u,
    prizeId: _full,
    drawIndex: 23,
    createdAt: DateTime.utc(2026),
  );

  /// Runs the tie: those in [joins] are at the limit and answer join (true)
  /// or skip (false); then the host draws (or awards the only one left).
  Future<(_StatefulRepo, UserId?, List<String>)> tie(
    List<Winner> holding,
    List<UserId> bingo,
    Map<UserId, bool> joins, {
    int seed = 0,
  }) async {
    final (h, repo) = await _setup(
      holding,
      bingo,
      prizes: prizes,
      endOfGamePrizes: const [],
    );
    // The tie draw is seeded by the cards hash: change it to change who wins.
    repo.game = repo.game.copyWith(cardsHash: 'cc$seed');
    repo._emitGame();
    await pumpEventQueue(times: 50);
    final claims = [for (final u in bingo) cheia(u)];
    for (final c in claims) {
      h.results[c.id] = const ClaimResult(verdict: ClaimVerdict.valid);
    }
    repo.emitClaims(claims);
    await pumpEventQueue(times: 50);
    expect(await h.askTieOptIns(claims), isTrue);
    await pumpEventQueue(times: 50);
    for (final MapEntry(key: uid, value: join) in joins.entries) {
      final c = repo.claims.firstWhere((x) => x.uid == uid);
      expect(c.status, ClaimStatus.awaitingChoice, reason: '$uid is asked');
      await repo.chooseClaim(
        repo.game.id,
        c.id,
        join ? ClaimChoice.join : ClaimChoice.skip,
      );
      await pumpEventQueue(times: 50);
    }
    final live = h.tieState([
      for (final c in repo.claims)
        if (c.prizeId == _full) c,
    ]).contenders;
    UserId? winner;
    if (live.isEmpty) {
      await h.releaseSkippedTie(_full);
    } else if (live.length == 1) {
      winner = live.single.uid;
      await h.awardSoleTied(live.single);
    } else {
      winner = await h.drawTie(live);
      await h.confirmTie(live, winner!);
    }
    final log = await _drive(
      h,
      repo,
      (c, g) => fail('nobody is asked to choose here: $c'),
    );
    return (repo, winner, log);
  }

  /// Runs [body] with several seeds until the draw went both ways: the
  /// holder [_a] winning and someone else winning.
  Future<void> bothWays(Future<UserId?> Function(int seed) body) async {
    final seen = <bool>{};
    for (var i = 0; i < 30 && seen.length < 2; i++) {
      seen.add(await body(i) == _a);
    }
    expect(seen, {true, false}, reason: 'draw never went both ways');
  }

  Set<PrizeId> held(_StatefulRepo r, UserId u) => {
    for (final w in r.game.winners)
      if (w.uid == u) w.prizeId,
  };

  test('tie 1: nobody holds a prize, drawn among them', () async {
    final (repo, w, _) = await tie(const [], [_a, _b], const {});
    final other = w == _a ? _b : _a;
    expect(held(repo, w!), {_full});
    expect(held(repo, other), isEmpty);
    expect(repo.game.finalRaffle, isEmpty);
  });

  test('tie 2: the holder joins; winning swaps, the old prize goes to the '
      'other', () async {
    await bothWays((seed) async {
      final (repo, w, log) = await tie([_w(_ver, _a)], [_a, _b], {
        _a: true,
      }, seed: seed);
      if (w == _a) {
        expect(held(repo, _a), {_full}, reason: '$log');
        expect(held(repo, _b), {_ver}, reason: '$log');
      } else {
        expect(held(repo, _b), {_full});
        expect(held(repo, _a), {_ver});
      }
      expect(repo.game.finalRaffle, isEmpty);
      return w;
    });
  });

  test(
    'tie 3: the holder skips; keeps theirs, the only other takes it',
    () async {
      final (repo, w, _) = await tie([_w(_ver, _a)], [_a, _b], {_a: false});
      expect(w, _b);
      expect(held(repo, _a), {_ver});
      expect(held(repo, _b), {_full});
    },
  );

  test('tie 4: the holder joins with 2 others; if the holder wins, the old '
      'prize is drawn between the other 2', () async {
    await bothWays((seed) async {
      final (repo, w, log) = await tie([_w(_ver, _a)], [_a, _b, _c], {
        _a: true,
      }, seed: seed);
      if (w == _a) {
        expect(held(repo, _a), {_full}, reason: '$log');
        expect(
          log.where((l) => l.startsWith('raffle')).single,
          startsWith('raffle p2 among [b, c]'),
        );
        expect(repo.game.winnersOf(_ver).single.uid, isIn([_b, _c]));
      } else {
        expect(held(repo, w!), {_full});
        expect(held(repo, _a), {_ver});
        expect(log.where((l) => l.startsWith('raffle')), isEmpty);
      }
      expect(repo.game.finalRaffle, isEmpty);
      return w;
    });
  });

  test('tie 5: everyone holds, only one swaps; the old prize goes to the '
      'final draw', () async {
    final (repo, w, _) = await tie([_w(_ver, _a), _w(_hor, _b)], [_a, _b], {
      _a: true,
      _b: false,
    });
    expect(w, _a);
    expect(held(repo, _a), {_full});
    expect(held(repo, _b), {_hor});
    expect(repo.game.finalRaffle, [_ver]);
  });

  test('tie 6: everyone holds, both swap; the winner swaps, the old prize '
      'goes to the final draw, the other is unchanged', () async {
    await bothWays((seed) async {
      final (repo, w, _) = await tie([_w(_ver, _a), _w(_hor, _b)], [_a, _b], {
        _a: true,
        _b: true,
      }, seed: seed);
      final other = w == _a ? _b : _a;
      expect(held(repo, w!), {_full});
      expect(held(repo, other), {w == _a ? _hor : _ver});
      expect(repo.game.finalRaffle, [w == _a ? _ver : _hor]);
      return w;
    });
  });

  test('tie 7: everyone holds, nobody swaps; the new prize goes to the '
      'final draw', () async {
    final (repo, w, _) = await tie([_w(_ver, _a), _w(_hor, _b)], [_a, _b], {
      _a: false,
      _b: false,
    });
    expect(w, isNull);
    expect(held(repo, _a), {_ver});
    expect(held(repo, _b), {_hor});
    expect(repo.game.finalRaffle, [_full]);
  });
}

/// Report 2026-12-17: one prize of the final draw showed twice on the result
/// page (same winner: the draw is deterministic, so a second draw of the
/// same prize picks the same person).
void _noDuplicateWinner() {
  test('(n) a final draw already decided is not opened again while its '
      'winner is not visible yet', () async {
    final (h, repo) = await _setup(const [], [_a, _b, _c]);
    repo.emitClaims(const []);
    // Drawn (winner on screen) but the prize write not seen yet.
    repo.game = repo.game.copyWith(
      winners: [_w(_hor, _a), _w(_ver, _b), _w(_full, _c)],
      finalRaffle: const [_und],
      raffle: const Raffle(
        prizeId: _und,
        candidates: [_a, _b, _c],
        kind: RaffleKind.finalDraw,
        winner: _b,
      ),
    );
    repo._emitGame();
    await pumpEventQueue(times: 50);
    await h.endEarly();
    await pumpEventQueue(times: 50);
    expect(repo.game.raffle?.winner, _b, reason: 'not reopened');
    expect(repo.finishCalls, 0);
  });

  test(
    '(o) SORTEAR on a prize that already has its winner adds no copy',
    () async {
      final (h, repo) = await _setup(const [], [_a, _b, _c]);
      repo.emitClaims(const []);
      repo.game = repo.game.copyWith(
        winners: [_w(_hor, _a), _w(_ver, _b), _w(_full, _c), _w(_und, _b)],
        finalRaffle: const [_und],
        raffle: const Raffle(
          prizeId: _und,
          candidates: [_a, _b, _c],
          kind: RaffleKind.finalDraw,
        ),
      );
      repo._emitGame();
      await pumpEventQueue(times: 50);
      await h.runRaffle();
      await pumpEventQueue(times: 50);
      expect(repo.game.winnersOf(_und), hasLength(1));
    },
  );
}
