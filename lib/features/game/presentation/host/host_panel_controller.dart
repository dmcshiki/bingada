import 'dart:async';

import 'package:tokingo/core/types/ids.dart';
import 'package:tokingo/features/game/domain/entities/claim.dart';
import 'package:tokingo/features/game/domain/entities/game.dart';
import 'package:tokingo/features/game/domain/entities/prize.dart';
import 'package:tokingo/features/game/domain/repositories/game_repository.dart';
import 'package:tokingo/features/game/domain/services/bingo_verifier.dart';
import 'package:tokingo/features/game/domain/services/prize_policy_evaluator.dart';
import 'package:tokingo/features/game/domain/usecases/usecases.dart';
import 'package:tokingo/features/game/presentation/common/game_watch_controller.dart';

/// Host panel (11/12): manual draw, auto-verification of the claims queue,
/// confirm/reject, tie handling and early end.
class HostPanelController extends GameWatchController {
  HostPanelController({
    required super.code,
    required super.repository,
    super.trackUnderdog = true,
    required this._drawNext,
    required VerifyClaim verifyClaim,
    required ResolveClaim resolveClaim,
    required this._resolveTie,
    required this._confirmPrize,
    required this._endGame,
    this._verifier = const BingoVerifier(),
    this._awardUnderdog,
    super.presence,
  }) : _verify = verifyClaim,
       _resolve = resolveClaim;

  /// Azarão by elimination; null in tests or when not registered.
  final AwardUnderdog? _awardUnderdog;
  bool _awarding = false;

  @override
  void onGameChanged(Game? previous, Game next) {
    super.onGameChanged(previous, next);
    _revealIfAutoAbandoned(next);
    final award = _awardUnderdog;
    if (award == null || _awarding) return;
    // Only when a ball was added and the game still has an open azarão.
    if (previous != null && next.draws.length == previous.draws.length) return;
    if (!AwardUnderdog.hasPending(next)) return;
    _awarding = true;
    unawaited(() async {
      try {
        await award(next);
      } on Object {
        // Retried on the next ball; EndGame also settles it at the end.
      } finally {
        _awarding = false;
      }
    }());
  }

  bool _revealing = false;

  /// The game was auto-abandoned for inactivity (by any client): the host
  /// device still holds the seed, so it reveals it for the audit.
  void _revealIfAutoAbandoned(Game g) {
    if (_revealing || g.status != GameStatus.abandoned || g.drawSeed != null) {
      return;
    }
    _revealing = true;
    unawaited(() async {
      try {
        await _endGame(g, status: GameStatus.abandoned);
      } on Object {
        // No seed on this device (another host browser): nothing to reveal.
      }
    }());
  }

  final DrawNext _drawNext;
  final VerifyClaim _verify;
  final ResolveClaim _resolve;
  final ResolveTie _resolveTie;
  final ConfirmPrize _confirmPrize;
  final EndGame _endGame;
  final BingoVerifier _verifier;

  /// Auto-verification results keyed by claim id (local to the host).
  final Map<ClaimId, ClaimResult> results = {};
  final Set<ClaimId> _awaitingSeen = {};
  final Set<ClaimId> _autoRejected = {};
  final Set<ClaimId> _verifying = {};

  bool busy = false;
  String? actionError;

  /// Marks the host online in RTDB (players see 09d when this drops).
  /// Ticks once a second while a countdown matters (tie window, players
  /// late to answer), so the panel updates without other events.
  Timer? _tick;

  bool get _hasCountdown => claims.any(
    (c) =>
        c.status == ClaimStatus.awaitingChoice ||
        (c.status == ClaimStatus.pending && tieWindowLeft(c) > Duration.zero),
  );

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  @override
  Future<void> start() async {
    await super.start();
    // Also repaint on the tick right after the last countdown ends: the
    // previous paint may have shown "Aguarde 1s" with only ms left, and with
    // no repaint the button stayed stuck there.
    var counting = false;
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      final was = counting;
      counting = _hasCountdown;
      if (counting || was) notifyListeners();
    });
    final g = game;
    final presence = presenceRepository;
    if (g == null || presence == null) return;
    try {
      await presence.announceHost(g.id);
    } on Object {
      // Presence is best-effort; the panel keeps working without it.
    }
  }

  @override
  void notifyListeners() {
    _verifyPending();
    super.notifyListeners();
  }

  /// When this panel first saw each claim (local clock).
  final Map<ClaimId, DateTime> _seenAt = {};

  /// A valid BINGO can only be confirmed this long after the first one of
  /// its prize and ball reached the host: others who closed on the same
  /// number get time to call, so a tie is not decided by reflexes.
  Duration tieWindow = Duration.zero;

  /// How long a player may take to answer (keep/swap, join/skip) before the
  /// host may answer for them: nobody can hold the room forever.
  static const answerTimeout = Duration(seconds: 60);

  /// Time left before [claim] may be confirmed (zero when it may).
  Duration tieWindowLeft(Claim claim) {
    DateTime? first;
    for (final c in claims) {
      if (c.prizeId != claim.prizeId || c.drawIndex != claim.drawIndex) {
        continue;
      }
      // Only valid BINGOs open the window: an invalid one sent right after
      // the ball must not use it up (round 2, 1.1).
      if (c.id != claim.id && withResult(c).verdict != ClaimVerdict.valid) {
        continue;
      }
      final at = _seenAt[c.id];
      if (at != null && (first == null || at.isBefore(first))) first = at;
    }
    if (first == null) return Duration.zero;
    final left = first.add(tieWindow).difference(now());
    return left.isNegative ? Duration.zero : left;
  }

  /// Claims whose player is past [answerTimeout] without answering.
  List<Claim> get overdueAnswers => [
    for (final c in claims)
      if (c.status == ClaimStatus.awaitingChoice &&
          !c.answered &&
          now().difference(_seenAt[c.id] ?? now()) >= answerTimeout)
        c,
  ];

  /// The player did not answer in time: the host answers the safe default
  /// for them (skip the tie / keep what they had). Applied like any answer.
  Future<bool> answerForPlayer(Claim c) => _run(() async {
    if (c.tieOptIn) {
      await repository.chooseClaim(game!.id, c.id, ClaimChoice.skip);
    } else {
      await repository.chooseClaim(
        game!.id,
        c.id,
        null,
        releasePrizeId: c.offerPrizeId ?? c.prizeId,
      );
    }
  });

  void _verifyPending() {
    final g = game;
    if (g == null) return;
    for (final c in claims) {
      // Awaiting answers restart their clock when they (re)enter that state.
      final key = c.status == ClaimStatus.awaitingChoice ? c.id : null;
      if (key != null && !_awaitingSeen.contains(key)) {
        _awaitingSeen.add(key);
        _seenAt[key] = now();
      } else if (c.status != ClaimStatus.awaitingChoice) {
        _awaitingSeen.remove(c.id);
        _seenAt.putIfAbsent(c.id, now);
      }
    }
    for (final c in claims) {
      if (c.status != ClaimStatus.pending) continue;
      if (results.containsKey(c.id) || _verifying.contains(c.id)) continue;
      _verifying.add(c.id);
      unawaited(_runVerify(g, c));
    }
  }

  Future<void> _runVerify(Game g, Claim c) async {
    try {
      results[c.id] = await _verify(g, c, claims);
    } on Object catch (e) {
      results[c.id] = ClaimResult(
        verdict: ClaimVerdict.tampered,
        reason: 'Falha ao verificar: $e',
      );
    } finally {
      _verifying.remove(c.id);
      super.notifyListeners();
      // An invalid BINGO is refused right away: it must not hold SORTEAR.
      scheduleMicrotask(_drainAnswers);
    }
  }

  /// Claim with the verdict applied (for tie detection and display).
  Claim withResult(Claim c) {
    final r = results[c.id];
    return r == null ? c : c.copyWith(verdict: r.verdict, matched: r.matched);
  }

  /// R28: SORTEAR blocked while there is a pending claim for this draw.
  String? get drawBlockedReason {
    final g = game;
    if (g == null) return 'Carregando…';
    if (g.status != GameStatus.running) return 'O jogo não está em andamento';
    if (g.draws.length >= g.template.pool.length) {
      return 'Todos os números já saíram';
    }
    if (pendingClaims.isNotEmpty) {
      return 'Confira os pedidos de BINGO antes de sortear o próximo número';
    }
    if (g.raffle case final r? when r.winner == null) {
      final label = g.prizeById(r.prizeId)?.label ?? 'prêmio';
      return 'Faça o sorteio de $label antes de seguir';
    }
    if (claims.any(
      (c) => c.status == ClaimStatus.awaitingChoice && c.tieOptIn,
    )) {
      return 'Aguardando quem já está no limite decidir se entra no desempate';
    }
    if (claims.any((c) => c.status == ClaimStatus.awaitingChoice)) {
      return 'Aguardando o ganhador escolher quais prêmios ficam';
    }
    return null;
  }

  /// The tie that started with [seed], as it is now: anyone else whose
  /// valid BINGO for the same prize and ball arrived later joins it.
  List<Claim> liveTie(List<Claim> seed) {
    if (seed.isEmpty) return const [];
    final first = seed.first;
    final ids = {for (final s in seed) s.id};
    return [
      for (final c in claims)
        if (c.prizeId == first.prizeId &&
            c.drawIndex == first.drawIndex &&
            (ids.contains(c.id) ||
                (c.status == ClaimStatus.pending &&
                    withResult(c).verdict == ClaimVerdict.valid)))
          withResult(c),
    ];
  }

  /// 2+ valid claims for the current prize at the same drawIndex (12a).
  List<Claim> tiedFor(Claim claim) {
    final g = game;
    if (g == null) return const [];
    final candidates = [
      for (final c in claims)
        if (c.prizeId == claim.prizeId) withResult(c),
    ];
    final tied = _verifier.tiedValidClaims(candidates);
    return tied.any((c) => c.id == claim.id) ? tied : const [];
  }

  Future<bool> _run(Future<void> Function() action) async {
    if (busy) return false;
    busy = true;
    actionError = null;
    super.notifyListeners();
    try {
      await action();
      return true;
    } on GameFailure catch (e) {
      actionError = e.message.isEmpty ? _failureText(e.code) : e.message;
      return false;
    } on Object catch (e) {
      actionError = 'Algo deu errado: $e';
      return false;
    } finally {
      busy = false;
      super.notifyListeners();
      // Answers that arrived while busy were not applied: do it now.
      scheduleMicrotask(_drainAnswers);
    }
  }

  String _failureText(GameFailureCode code) => switch (code) {
    GameFailureCode.pendingClaims => 'Há pedidos de BINGO pendentes.',
    GameFailureCode.notHost => 'Seed do sorteio ausente neste dispositivo.',
    GameFailureCode.finished => 'A partida já terminou.',
    _ => 'Não foi possível concluir a ação.',
  };

  Future<void> draw() async {
    final g = game;
    if (g == null || drawBlockedReason != null || busy) return;
    drawing = true;
    // Short minimum so the press always gets visible feedback and fast
    // double taps cannot queue a second ball.
    await _run(
      () => Future.wait([
        _drawNext(g),
        Future<void>.delayed(const Duration(milliseconds: 450)),
      ]),
    );
    drawing = false;
    super.notifyListeners();
  }

  /// True while SORTEAR is running (button shows a loader).
  bool drawing = false;

  Future<bool> reject(Claim claim) async {
    final g = game;
    final r = results[claim.id];
    if (g == null) return false;
    return await _run(
      () => _resolve(
        g,
        claim,
        r ?? const ClaimResult(verdict: ClaimVerdict.missed),
        accept: false,
      ),
    );
  }

  /// Single valid claim: accept + confirm prize (or ask to keep/swap).
  Future<bool> confirmSingle(Claim claim) async {
    final r = results[claim.id];
    if (game == null || r == null) return false;
    final wait = tieWindowLeft(claim);
    if (wait > Duration.zero) {
      actionError =
          'Aguarde ${wait.inSeconds + 1}s: outros podem ter fechado no mesmo número.';
      super.notifyListeners();
      return false;
    }
    return await _run(() async {
      final choosing = _choosingSameDraw(claim);
      if (choosing.isEmpty) return _award(claim, r, claim.prizeId);
      final g = await _fresh();
      for (final c in choosing) {
        await _repoUpdate(g, _reopened(c));
      }
    });
  }

  /// Valid claims of others for the same prize and ball whose player is
  /// still deciding which prizes to keep: they are really a tie, so the
  /// choice waits for the tiebreak.
  List<Claim> _choosingSameDraw(Claim claim) => [
    for (final c in claims)
      if (c.id != claim.id &&
          c.uid != claim.uid &&
          c.prizeId == claim.prizeId &&
          c.drawIndex == claim.drawIndex &&
          c.status == ClaimStatus.awaitingChoice &&
          !c.tieOptIn)
        c,
  ];

  /// Valid claims of others for the same prize and ball still waiting for
  /// the host.
  bool _pendingSameDraw(Claim claim) => claims.any(
    (o) =>
        o.id != claim.id &&
        o.uid != claim.uid &&
        o.prizeId == claim.prizeId &&
        o.drawIndex == claim.drawIndex &&
        o.status == ClaimStatus.pending &&
        withResult(o).verdict == ClaimVerdict.valid,
  );

  /// Back in line as a plain valid claim, without any answer.
  Claim _reopened(Claim c) => c.copyWith(
    status: ClaimStatus.pending,
    verdict: ClaimVerdict.valid,
    offerPrizeId: null,
    choice: null,
    releasePrizeId: null,
    tieOptIn: false,
  );

  /// 12b: deterministic draw among the tied players.
  Future<UserId?> drawTie(List<Claim> tied) async {
    final g = game;
    if (g == null) return null;
    UserId? winner;
    await _run(() async {
      winner = await _resolveTie(g, [
        for (final c in tied) c.uid,
      ], prizeId: tied.first.prizeId);
    });
    return winner;
  }

  /// 12b: confirms the tie winner; other tied claims become `tied` and stay
  /// in line in case the winner keeps a prize they already had.
  Future<bool> confirmTie(List<Claim> tied, UserId winner) async {
    if (game == null) return false;
    return await _run(() async {
      final g = await _fresh();
      final win = _live(tied.firstWhere((c) => c.uid == winner));
      await _parkOthers(g, win);
      await _award(
        win,
        results[win.id],
        win.prizeId,
        tieBreak: true,
        swap: win.tieOptIn,
      );
    });
  }

  /// Every other claim still pending in the same tie as [win] becomes
  /// `tied` (in line in case the winner gives the prize up).
  Future<void> _parkOthers(Game g, Claim win) async {
    for (final c in claims) {
      if (c.id == win.id ||
          c.prizeId != win.prizeId ||
          c.drawIndex != win.drawIndex ||
          c.status != ClaimStatus.pending ||
          // Only valid BINGOs wait in line for a released prize.
          withResult(c).verdict != ClaimVerdict.valid) {
        continue;
      }
      final r = results[c.id];
      await _repoUpdate(
        g,
        c.copyWith(
          status: ClaimStatus.tied,
          verdict: r?.verdict ?? ClaimVerdict.valid,
          matched: r?.matched ?? c.matched,
        ),
      );
    }
  }

  // ------------------------------------------------------- keep or swap

  final Set<ClaimId> _choosing = {};

  @override
  void onClaimsChanged(List<Claim> next, {required bool first}) {
    super.onClaimsChanged(next, first: first);
    _drainAnswers();
  }

  /// Applies answered choices (one at a time). While another action runs it
  /// waits: [_run] calls this again when it finishes, so no answer is lost.
  /// Also ends the game when the last choice was applied.
  void _drainAnswers() {
    if (busy || game == null) return;
    for (final c in claims) {
      final r = results[c.id];
      if (c.status != ClaimStatus.pending ||
          r == null ||
          r.verdict == ClaimVerdict.valid) {
        continue;
      }
      // Once per claim: if the write fails it stays for the host to refuse
      // by hand, instead of retrying in a loop.
      if (!_autoRejected.add(c.id)) continue;
      unawaited(_run(() => _resolve(game!, c, r, accept: false)));
      return;
    }
    for (final c in claims) {
      if (c.status != ClaimStatus.awaitingChoice || !c.answered) continue;
      if (!_choosing.add(c.id)) continue;
      unawaited(
        _run(() => c.tieOptIn ? _applyOptIn(c) : _applyChoice(c))
            .whenComplete(() => _choosing.remove(c.id)),
      );
      return;
    }
    final g = game!;
    if (g.status == GameStatus.running &&
        g.draws.isNotEmpty &&
        _winnable(g).isEmpty &&
        (g.raffle == null || g.raffle!.winner != null) &&
        !_drawnNotRecorded(g) &&
        !claims.any(
          (c) =>
              c.status == ClaimStatus.awaitingChoice ||
              c.status == ClaimStatus.pending,
        )) {
      unawaited(_run(_endIfDone));
    }
  }

  /// The next final-draw prize was already drawn, but its winner is not
  /// recorded yet. Waiting is all there is to do: acting again would draw it
  /// twice, and retrying on every pass would never stop.
  static bool _drawnNotRecorded(Game g) {
    final next = g.pendingFinalRaffle.firstOrNull;
    return next != null && g.raffle?.prizeId == next;
  }

  Future<Game> _fresh() async {
    final g = game!;
    return await repository.getGame(g.id) ?? g;
  }

  static const _policy = PrizePolicyEvaluator();

  /// Winning [prize] would exceed the room's limit for [uid] (count or the
  /// "who won X may compete for Y" matrix), so they must give one up.
  static bool _needsChoice(Game g, UserId uid, PrizeId prize) => _policy
      .releaseOptions(
        held: _policy.heldBy(uid, g.winners, except: prize),
        offer: prize,
        policy: g.prizePolicy,
      )
      .isNotEmpty;

  Claim _asValid(Claim c, ClaimResult? r, PrizeId prize, ClaimStatus status) =>
      c.copyWith(
        status: status,
        verdict: r?.verdict ?? ClaimVerdict.valid,
        matched: r?.matched ?? c.matched,
        offerPrizeId: prize == c.prizeId ? null : prize,
        // From here on an awaitingChoice is about which prizes to keep.
        tieOptIn: false,
      );

  /// Gives [prize] to the player of [c]. When that would exceed the room's
  /// limit they are asked first (`awaitingChoice`); [_applyChoice] continues.
  /// With [swap] (a tied player at the limit who chose to join the draw)
  /// they are not asked: they trade the prize they held for this one.
  Future<void> _award(
    Claim c,
    ClaimResult? r,
    PrizeId prize, {
    bool tieBreak = false,
    bool raffled = false,
    bool swap = false,
  }) async {
    final g = await _fresh();
    // One winner per prize. A BINGO that reaches the host after the prize
    // was already confirmed must not become a second winner: same ball, it
    // waits in line (tied) in case the winner gives it up; later, it lost.
    if (g.winnersOf(prize).isNotEmpty) {
      final sameBall = g
          .winnersOf(prize)
          .any((w) => w.drawIndex == c.drawIndex);
      await _repoUpdate(
        g,
        sameBall
            ? _asValid(c, r, prize, ClaimStatus.tied)
            : c.copyWith(
                status: ClaimStatus.rejected,
                verdict: ClaimVerdict.missed,
              ),
      );
      return _endIfDone();
    }
    if (_needsChoice(g, c.uid, prize)) {
      final give = swap
          ? _policy
                .releaseOptions(
                  held: _policy.heldBy(c.uid, g.winners, except: prize),
                  offer: prize,
                  policy: g.prizePolicy,
                )
                .where((p) => p != prize)
                .toList()
          : const <PrizeId>[];
      // One prize to trade: done. Several (a limit over 1): they pick.
      if (give.length == 1) return _swap(g, c, r, prize, give.single);
      await _repoUpdate(g, _asValid(c, r, prize, ClaimStatus.awaitingChoice));
      return;
    }
    await _repoUpdate(g, _asValid(c, r, prize, ClaimStatus.confirmed));
    await _confirmPrize(g, [
      Winner(
        prizeId: prize,
        uid: c.uid,
        drawIndex: c.drawIndex,
        tieBreak: tieBreak,
        raffled: raffled,
      ),
    ]);
  }

  /// [c]'s player trades [held] for [prize]; [held] goes to those tied with
  /// them who have room for it ([_handOut]).
  Future<void> _swap(
    Game g,
    Claim c,
    ClaimResult? r,
    PrizeId prize,
    PrizeId held,
  ) async {
    await repository.setWinners(g.id, [
      for (final w in g.winners)
        if (!(w.uid == c.uid && w.prizeId == held)) w,
      Winner(
        prizeId: prize,
        uid: c.uid,
        drawIndex: c.drawIndex,
        tieBreak: true,
      ),
    ]);
    await _repoUpdate(
      g,
      _asValid(
        c,
        r,
        prize,
        ClaimStatus.confirmed,
      ).copyWith(releasePrizeId: held),
    );
    await _handOut(held, c);
  }

  /// A prize [from]'s player let go of (not the one they bingoed): it goes
  /// to the others tied with them who can still take it. One takes it, 2+
  /// draw for it on screen; nobody (everyone at the limit) → final draw.
  Future<void> _handOut(PrizeId prizeId, Claim from) async {
    final g = await _fresh();
    final prize = g.prizeById(prizeId);
    final pool = <UserId, Claim>{};
    for (final o in claims) {
      if (o.id == from.id ||
          o.uid == from.uid ||
          o.prizeId != from.prizeId ||
          o.drawIndex != from.drawIndex ||
          o.status != ClaimStatus.tied ||
          withResult(o).verdict != ClaimVerdict.valid ||
          prize == null ||
          !_policy.isEligible(
            uid: o.uid,
            target: prize,
            winners: g.winners,
            policy: g.prizePolicy,
          )) {
        continue;
      }
      pool[o.uid] ??= o;
    }
    if (pool.isEmpty) return _releaseFree(prizeId, releasedBy: from.uid);
    if (pool.length == 1) {
      final next = pool.values.single;
      await _award(
        next,
        results[next.id],
        prizeId,
        tieBreak: true,
        raffled: true,
      );
      return _endIfDone();
    }
    await repository.setRaffle(
      g.id,
      Raffle(
        prizeId: prizeId,
        candidates: pool.keys.toList(),
        kind: RaffleKind.released,
        releasedBy: from.uid,
      ),
    );
  }

  /// Applies the player's answer. The prize they let go goes to the others
  /// tied with them: one other takes it, 3+ draw among themselves. Without a
  /// tie it goes back into play.
  Future<void> _applyChoice(Claim c) async {
    final g = await _fresh();
    if (c.offerPrizeId == null && _pendingSameDraw(c)) {
      await _repoUpdate(g, _reopened(c));
      return;
    }
    final offer = c.offerPrizeId ?? c.prizeId;
    final heldIds = _policy.heldBy(c.uid, g.winners, except: offer);
    // The prize given up: explicit answer, or the legacy keep/swap.
    var release = c.releasePrizeId;
    if (release == null && c.choice == ClaimChoice.swap) {
      final options = _policy.releaseOptions(
        held: heldIds,
        offer: offer,
        policy: g.prizePolicy,
      );
      release = options.firstWhere((p) => p != offer, orElse: () => offer);
      if (release == offer && heldIds.isNotEmpty) release = heldIds.first;
    }
    release ??= offer;
    Winner? held;
    if (release != offer) {
      for (final w in g.winners) {
        if (w.uid == c.uid && w.prizeId == release) {
          held = w;
          break;
        }
      }
      // The player writes this field: a prize they do not hold would let
      // them keep both. Treat it as giving up the offer.
      if (held == null && heldIds.isNotEmpty) release = offer;
    }
    final pool = [
      for (final o in claims)
        if (o.id != c.id &&
            o.prizeId == c.prizeId &&
            o.drawIndex == c.drawIndex &&
            o.status == ClaimStatus.tied &&
            o.verdict == ClaimVerdict.valid)
          o,
    ];
    final tie =
        pool.isNotEmpty || g.winnersOf(c.prizeId).any((w) => w.tieBreak);
    PrizeId released;
    if (release != offer) {
      await repository.setWinners(g.id, [
        for (final w in g.winners)
          if (w != held) w,
        Winner(
          prizeId: offer,
          uid: c.uid,
          drawIndex: c.drawIndex,
          tieBreak: tie,
          // Synthetic claim of a raffle win (see runRaffle).
          raffled: c.offerPrizeId == c.prizeId,
        ),
      ]);
      await _repoUpdate(g, c.copyWith(status: ClaimStatus.confirmed));
      if (held == null) return _endIfDone();
      released = held.prizeId;
    } else {
      await _repoUpdate(g, c.copyWith(status: ClaimStatus.declined));
      released = offer;
    }
    // Those tied with them only completed this claim's prize: a different
    // prize they released (the one they held) is not theirs to take.
    if (released != c.prizeId) return _handOut(released, c);
    if (pool.isEmpty) return _releaseFree(released, releasedBy: c.uid);
    if (pool.length == 1) {
      final next = pool.single;
      await _award(
        next,
        results[next.id],
        released,
        tieBreak: true,
        raffled: true,
      );
      return;
    }
    // 2+ others bingoed with them: drawn on screen among those.
    await repository.setRaffle(
      g.id,
      Raffle(
        prizeId: released,
        candidates: [for (final o in pool) o.uid],
        kind: RaffleKind.released,
        releasedBy: c.uid,
      ),
    );
  }

  /// Players who already let [prize] go in this game: kept another prize
  /// over it, or released it for a new one.
  Set<UserId> _gaveUp(PrizeId prize) => {
    for (final uid in {for (final c in claims) c.uid})
      if (prizesGivenUp(uid, claims).contains(prize)) uid,
  };

  /// A prize nobody tied for was given up: it leaves the game and waits
  /// for the final draw, among every player, once nothing else is left.
  Future<void> _releaseFree(PrizeId prizeId, {UserId? releasedBy}) async {
    final g = await _fresh();
    if (g.prizeById(prizeId) != null &&
        !g.isWon(prizeId) &&
        !g.finalRaffle.contains(prizeId)) {
      await repository.setFinalRaffle(g.id, [...g.finalRaffle, prizeId]);
    }
    await _endIfDone();
  }

  // ------------------------------------------------------------ raffle

  /// Host presses SORTEAR on a pending [Raffle]: seeded, auditable pick
  /// (same as the tiebreak), shown on the stream, then the prize goes out.
  Future<bool> runRaffle() async {
    final r = game?.raffle;
    if (r == null || r.winner != null) return false;
    return _run(() async {
      final g = await _fresh();
      // Already has its winner (drawn before): never a second copy.
      if (g.isWon(r.prizeId) && r.kind != RaffleKind.underdogTie) {
        return _endIfDone();
      }
      final uid = await _resolveTie(g, r.candidates, prizeId: r.prizeId);
      await repository.setRaffle(g.id, r.copyWith(winner: uid));
      // One of those who bingoed with the releaser: their claim carries the
      // prize (and the limit check, if they hit it).
      for (final o in claims.reversed) {
        if (o.uid == uid &&
            o.status == ClaimStatus.tied &&
            (o.prizeId == r.prizeId || r.kind == RaffleKind.released)) {
          await _award(
            o,
            results[o.id],
            r.prizeId,
            tieBreak: true,
            raffled: r.kind == RaffleKind.released,
          );
          return;
        }
      }
      // Already holds a prize: they choose (keep or swap) like after a
      // BINGO; [_applyChoice] passes on whatever they give up. Not in the
      // final draw: whoever is drawn there keeps it, whatever they hold.
      final finalDraw = r.kind == RaffleKind.finalDraw;
      if (!finalDraw && _needsChoice(g, uid, r.prizeId)) {
        await repository.offerRaffleWin(
          g.id,
          Claim(
            id: const ClaimId(''),
            uid: uid,
            prizeId: r.prizeId,
            drawIndex: g.draws.length,
            status: ClaimStatus.awaitingChoice,
            verdict: ClaimVerdict.valid,
            offerPrizeId: r.prizeId,
            createdAt: DateTime.now(),
          ),
        );
        return;
      }
      final w = Winner(
        prizeId: r.prizeId,
        uid: uid,
        drawIndex: g.draws.length,
        tieBreak: true,
        raffled: r.kind != RaffleKind.underdogTie,
      );
      if (g.prizes.any((p) => p.id == r.prizeId)) {
        await _confirmPrize(g, [w]);
      } else {
        await repository.awardPrize(g.id, winners: [w]);
      }
      // The next prize of the final draw, or the end of the game.
      await _endIfDone();
    });
  }

  // ------------------------------------------------- tie with opt-in

  /// Before a tie draw, tied players already at the limit are asked whether
  /// they join it or skip it (skipping leaves it to the others).
  /// False when it could not run now (another action was running): the
  /// caller must try again, or a late tied player would never be asked.
  Future<bool> askTieOptIns(List<Claim> tied) => _run(() async {
    final g = await _fresh();
    // Under "fewest prizes" someone holding more than the others cannot
    // win the draw: asking them would only stall the game.
    final can = tieContenders(
      [for (final c in tied) c.uid],
      g.winners,
      g.settings.tieBreak,
    ).toSet();
    for (final c in tied) {
      if (!can.contains(c.uid)) continue;
      final now = claims.firstWhere((o) => o.id == c.id, orElse: () => c);
      if (now.tieOptIn || now.status != ClaimStatus.pending) continue;
      if (!_needsChoice(g, c.uid, c.prizeId)) continue;
      await _repoUpdate(
        g,
        _asValid(
          now,
          results[c.id],
          c.prizeId,
          ClaimStatus.awaitingChoice,
        ).copyWith(tieOptIn: true),
      );
    }
  });

  /// A tie right now: who is still in it, who skipped, and whether someone
  /// still has to answer.
  TieState tieState(List<Claim> tied) {
    final ids = {for (final c in tied) c.id};
    final now = [
      for (final c in claims)
        if (ids.contains(c.id)) withResult(c),
    ];
    final live = [
      for (final c in now)
        if (c.status == ClaimStatus.pending) c,
    ];
    final g = game;
    final keep = g == null
        ? {for (final c in live) c.uid}
        : tieContenders(
            [for (final c in live) c.uid],
            g.winners,
            g.settings.tieBreak,
          ).toSet();
    return TieState(
      live: live,
      contenders: [
        for (final c in live)
          if (keep.contains(c.uid)) c,
      ],
      skipped: [
        for (final c in now)
          if (c.status == ClaimStatus.declined && c.tieOptIn) c,
      ],
      waiting: now.any(
        (c) => c.status == ClaimStatus.awaitingChoice && c.tieOptIn,
      ),
    );
  }

  /// Applies a join/skip answer: join puts the claim back in the tie.
  Future<void> _applyOptIn(Claim c) async {
    final g = await _fresh();
    await _repoUpdate(
      g,
      c.choice == ClaimChoice.skip
          ? c.copyWith(status: ClaimStatus.declined)
          : c.copyWith(status: ClaimStatus.pending, choice: null),
    );
  }

  /// Only one player left after the others skipped: they take the prize.
  /// The host is tied too and at the limit: answers join/skip right in the
  /// tiebreak screen (same answer a player gives on their phone).
  Future<bool> answerOwnTie(Claim c, {required bool join}) => _run(
    () => repository.chooseClaim(
      game!.id,
      c.id,
      join ? ClaimChoice.join : ClaimChoice.skip,
    ),
  );

  Future<bool> awardSoleTied(Claim c) => _run(() async {
    final live = _live(c);
    await _parkOthers(await _fresh(), live);
    await _award(
      live,
      results[live.id],
      live.prizeId,
      tieBreak: true,
      swap: live.tieOptIn,
    );
  });

  /// The latest copy of [c] (the screen may hold an older one).
  Claim _live(Claim c) =>
      claims.firstWhere((o) => o.id == c.id, orElse: () => c);

  /// Everyone in the tie skipped: the prize follows the room rule.
  Future<bool> releaseSkippedTie(PrizeId prize) =>
      _run(() => _releaseFree(prize));

  /// Ends the game once no prize is open and nobody is still choosing.
  /// Open prizes someone can still win. A prize every player already gave
  /// up stays unawarded: waiting for it would leave the game stuck.
  List<Prize> _winnable(Game g) {
    final everyone = {for (final p in players) p.uid};
    return [
      for (final p in g.openPrizes)
        if (everyone.isEmpty || !_gaveUp(p.id).containsAll(everyone)) p,
    ];
  }

  /// The host chose to end the game early: once the final draw is done it
  /// ends as abandoned, whatever is still open.
  bool _endingEarly = false;

  /// Before ending, the prizes nobody kept are drawn one at a time among
  /// every player (the host presses SORTEAR for each).
  Future<void> _endIfDone() async {
    final g = await _fresh();
    if (g.status != GameStatus.running) return;
    if (!_endingEarly && _winnable(g).isNotEmpty) return;
    if (claims.any((c) => c.status == ClaimStatus.awaitingChoice)) return;
    if (g.raffle case final r? when r.winner == null) return;
    // Its draw already has a winner whose prize is not visible yet: drawing
    // it again would pick the same person and record the prize twice.
    if (_drawnNotRecorded(g)) return;
    final next = g.pendingFinalRaffle.firstOrNull;
    if (next != null && players.isNotEmpty) {
      await repository.setRaffle(
        g.id,
        Raffle(
          prizeId: next,
          candidates: [for (final p in players) p.uid],
          kind: RaffleKind.finalDraw,
        ),
      );
      return;
    }
    await _endGame(
      g,
      status: _endingEarly ? GameStatus.abandoned : GameStatus.finished,
    );
  }

  Future<void> _repoUpdate(Game g, Claim c) => repository.updateClaim(g.id, c);

  /// Why the host cannot end the game early right now (null = allowed).
  String? get endBlockedReason {
    final g = game;
    if (g == null) return 'Carregando…';
    if (isFinished) return 'A partida já terminou';
    if (pendingClaims.isNotEmpty) {
      return 'Confira os pedidos de BINGO antes de encerrar o jogo';
    }
    if (claims.any((c) => c.status == ClaimStatus.awaitingChoice)) {
      return 'Aguarde o ganhador escolher qual prêmio fica antes de encerrar';
    }
    if (g.raffle case final r? when r.winner == null) {
      return 'Faça o sorteio pendente antes de encerrar';
    }
    return null;
  }

  /// 11c → abandoned. Blocked while claims wait (see [endBlockedReason]).
  /// The final draw still runs first (one SORTEAR per prize on the list).
  Future<bool> endEarly() async {
    final g = game;
    if (g == null) return false;
    final blocked = endBlockedReason;
    if (blocked != null) {
      actionError = blocked;
      super.notifyListeners();
      return false;
    }
    _endingEarly = true;
    return await _run(_endIfDone);
  }
}

/// A tie while tied players at the limit decide whether to join.
final class TieState {
  const TieState({
    required this.live,
    required this.contenders,
    required this.skipped,
    required this.waiting,
  });

  /// Still in the tie (pending claims).
  final List<Claim> live;

  /// Of [live], who actually competes: everyone on a plain draw, only
  /// those with the fewest prizes on [TieBreakRule.fewestPrizes].
  final List<Claim> contenders;

  /// Were at the limit and chose to skip.
  final List<Claim> skipped;

  /// Someone has not answered yet.
  final bool waiting;
}
