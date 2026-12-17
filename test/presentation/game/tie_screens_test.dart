// Tie screens (2026-12-17): the player sees what is in play and what they
// give up; the host's tiebreak draw is a modal that cannot be closed.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tokingo/core/types/ids.dart';
import 'package:tokingo/features/game/domain/entities/bingo_card.dart';
import 'package:tokingo/features/game/domain/entities/claim.dart';
import 'package:tokingo/features/game/domain/entities/game.dart';
import 'package:tokingo/features/game/domain/services/services.dart';
import 'package:tokingo/features/game/domain/usecases/usecases.dart';
import 'package:tokingo/features/game/presentation/common/tie_stakes.dart';
import 'package:tokingo/features/game/presentation/host/host_panel_controller.dart';
import 'package:tokingo/features/game/presentation/player/player_game_page.dart';
import 'package:tokingo/features/game/presentation/tiebreak/tiebreak_dialog.dart';

import 'game_fakes.dart';

const _caneca = PrizeId('p1'); // Horizontal
const _cafe = PrizeId('p2'); // Vertical
const _ana = UserId('ana'), _bia = UserId('bia');

Claim _tied(String id, UserId uid, {ClaimStatus s = ClaimStatus.pending}) =>
    Claim(
      id: ClaimId(id),
      uid: uid,
      prizeId: _cafe,
      drawIndex: 23,
      status: s,
      verdict: ClaimVerdict.valid,
      createdAt: DateTime.utc(2026),
    );

Winner _w(PrizeId p, UserId u) => Winner(prizeId: p, uid: u, drawIndex: 3);

List<Player> _players(List<UserId> uids) => [
  for (final u in uids)
    Player(
      uid: u,
      displayName: '${u.value} Silva',
      joinedAt: DateTime.utc(2026),
    ),
];

void main() {
  group('TieStakes', () {
    TieStakes stakes(List<Winner> winners, List<Claim> others) {
      final me = _tied('me', me_, s: ClaimStatus.awaitingChoice);
      return TieStakes.of(
        game: runningGame(winners: winners),
        claim: me,
        claims: [me, ...others],
        players: _players([me_, _ana, _bia]),
      );
    }

    test('names the prize in play and the one given up', () {
      final s = stakes([_w(_caneca, me_)], [_tied('a', _ana)]);
      expect(s.atStake, 'Vale-café (Vertical)');
      expect(s.giveUp, 'Caneca (Horizontal)');
      expect(s.giveUpGoesTo, 'vai para ana, que bingou junto');
    });

    test('two others with room: drawn between them', () {
      final s = stakes(
        [_w(_caneca, me_)],
        [_tied('a', _ana), _tied('b', _bia)],
      );
      expect(s.giveUpGoesTo, 'é sorteado entre ana e bia');
    });

    test('everyone else at the limit: goes to the final draw', () {
      final s = stakes(
        [_w(_caneca, me_), _w(const PrizeId('x'), _ana)],
        [_tied('a', _ana)],
      );
      expect(s.giveUpGoesTo, startsWith('vai para o sorteio final'));
    });
  });

  testWidgets('player opt-in shows what is in play and what is given up', (
    t,
  ) async {
    final repo = registerGameFakes(
      game: runningGame(winners: [_w(_caneca, me.uid)]),
    );
    t.view.physicalSize = const Size(1440, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(wrapGame(const PlayerGamePage(code: RoomCode('K7QP'))));
    await t.pump(const Duration(milliseconds: 50));
    repo.emitClaims([
      _tied(
        'mine',
        me.uid,
        s: ClaimStatus.awaitingChoice,
      ).copyWith(tieOptIn: true),
      _tied('host', hostUid),
    ]);
    await t.pump();
    await t.pump(const Duration(milliseconds: 50));
    expect(find.text('EM JOGO'), findsOneWidget);
    expect(find.text('Vale-café (Vertical)'), findsOneWidget);
    expect(find.text('SE ENTRAR E GANHAR, VOCÊ DEVOLVE'), findsOneWidget);
    expect(find.text('Caneca (Horizontal)'), findsOneWidget);
    expect(
      find.textContaining('vai para Daniel, que bingou junto'),
      findsOneWidget,
    );
  });

  testWidgets('tiebreak draw is a modal that cannot be closed', (t) async {
    final repo = registerGameFakes();
    repo.claims = [_tied('a', _ana), _tied('b', _bia)];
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
    await h.start();
    t.view.physicalSize = const Size(1440, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      wrapGame(
        Builder(
          builder: (context) => TextButton(
            onPressed: () => showDialog<void>(
              context: context,
              barrierDismissible: false,
              builder: (_) => TiebreakDialog(controller: h, tied: repo.claims),
            ),
            child: const Text('abrir'),
          ),
        ),
      ),
    );
    await t.tap(find.text('abrir'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 50));
    expect(find.text('SORTEAR DESEMPATE'), findsOneWidget);
    expect(find.byIcon(Icons.close), findsNothing, reason: 'no X button');

    // Esc and the back button do nothing.
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pump();
    final nav = t.state<NavigatorState>(find.byType(Navigator).first);
    await nav.maybePop();
    await t.pump();
    expect(find.text('SORTEAR DESEMPATE'), findsOneWidget);

    await t.pumpWidget(const SizedBox());
    h.dispose();
    await t.pump(const Duration(minutes: 5)); // let the controller's timers end
  });
}

const me_ = UserId('me');
