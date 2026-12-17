import 'package:flutter_test/flutter_test.dart';
import 'package:tokingo/core/types/ids.dart';
import 'package:tokingo/features/game/domain/entities/claim.dart';
import 'package:tokingo/features/game/domain/entities/game.dart';
import 'package:tokingo/features/game/domain/entities/prize.dart';
import 'package:tokingo/features/game/domain/services/services.dart';

import 'fixtures.dart';

void main() {
  const ds = DrawSequence();
  const audit = AuditService();
  final cards = [cardOf('alice'), cardOf('bob')];
  final hash = ds.cardsHash(cards);
  final seq = ds.sequence(
    finalSeedHex: ds.finalSeed(drawSeedHex: drawSeed, cardsHash: hash),
    template: template,
  );

  Game finished({String seed = drawSeed}) =>
      makeGame(seed: seed, cardsHash: hash, draws: seq.take(40).toList());

  test('seed not revealed', () {
    final r = audit.audit(game: makeGame(), cards: cards, claims: const []);
    expect(r.single.title, 'Seed ainda não revelada');
    expect(r.single.ok, isFalse);
  });

  test('happy path', () {
    final g = finished();
    final drawn = g.draws.toSet();
    final marked = [
      for (final (i, id) in cards[0].cells.indexed)
        if (id != null && drawn.contains(id)) i,
    ];
    final claim = makeClaim(drawIndex: 40, marked: marked);
    final verdict = const BingoVerifier()
        .verify(
          game: g,
          claim: claim,
          card: cards[0],
          expectedCard: cards[0],
          history: const [],
        )
        .verdict;
    final r = audit.audit(
      game: g,
      cards: cards,
      claims: [claim.copyWith(verdict: verdict)],
    );
    for (final c in r) {
      expect(c.ok, isTrue, reason: c.title);
    }
    expect(r.firstWhere((c) => c.title.startsWith('Números')).result, '40/40');
    expect(
      r.firstWhere((c) => c.title.startsWith('Cartelas sem')).result,
      '2/2',
    );
    expect(r.firstWhere((c) => c.title.startsWith('Pedidos')).result, '1/1');
  });

  test('tampered seed fails commit and draws', () {
    final r = audit.audit(
      game: finished(seed: '2' * 64),
      cards: cards,
      claims: const [],
    );
    expect(r.first.ok, isFalse);
    expect(r.firstWhere((c) => c.title.startsWith('Números')).ok, isFalse);
  });

  test('tampered card fails regeneration', () {
    final bad = [
      cards[0].copyWith(cells: [...cards[0].cells]..[0] = const ItemId('0:99')),
      cards[1],
    ];
    final r = audit.audit(game: finished(), cards: bad, claims: const []);
    expect(
      r.firstWhere((c) => c.title.startsWith('Cartelas sem')).result,
      '1/2',
    );
  });

  test('simultaneous prizes and a swap pass the audit', () {
    final full = makeGame(seed: drawSeed, cardsHash: hash, draws: seq);
    List<int> marksAt(int card, int n) {
      final drawn = seq.take(n).toSet();
      return [
        for (final (i, id) in cards[card].cells.indexed)
          if (id != null && drawn.contains(id)) i,
      ];
    }

    ClaimVerdict verdictOf(Claim c, int card, List<Winner> winners) =>
        const BingoVerifier()
            .verify(
              game: full.copyWith(winners: winners),
              claim: c,
              card: cards[card],
              expectedCard: cards[card],
              history: const [],
            )
            .verdict;

    int firstValid(int card, PrizeId prize) {
      for (var n = 1; n <= seq.length; n++) {
        final c = makeClaim(
          drawIndex: n,
          uid: cards[card].owner.value,
          prizeId: prize,
          marked: marksAt(card, n),
        );
        if (verdictOf(c, card, const []) == ClaimVerdict.valid) return n;
      }
      return -1;
    }

    const a = UserId('alice');
    const b = UserId('bob');
    final ha = firstValid(0, p1.id);
    final va = firstValid(0, p2.id);
    final hb = firstValid(1, p1.id);
    expect([ha, va, hb], everyElement(greaterThan(0)));
    final x = [ha, va, hb].reduce((m, e) => m > e ? m : e) + 1;
    final c1 = makeClaim(drawIndex: ha, marked: marksAt(0, ha));
    final c2 = makeClaim(
      id: 'c2',
      drawIndex: va,
      prizeId: p2.id,
      marked: marksAt(0, va),
    );
    final c3 = makeClaim(
      id: 'c3',
      uid: 'bob',
      drawIndex: x,
      marked: marksAt(1, x),
    );
    // Alice won Vertical, then Horizontal and kept Vertical (limit 1);
    // Bob later took Horizontal back from play.
    final winners = [
      Winner(prizeId: p2.id, uid: a, drawIndex: va),
      Winner(prizeId: p1.id, uid: b, drawIndex: x),
    ];
    final g = full.copyWith(winners: winners);
    final claims = [
      c1.copyWith(
        verdict: verdictOf(c1, 0, const []),
        // Vertical came first here (ball $va): she kept it over Horizontal.
        status: ClaimStatus.declined,
      ),
      c2.copyWith(
        verdict: verdictOf(c2, 0, const []),
        status: ClaimStatus.confirmed,
      ),
      c3.copyWith(
        verdict: verdictOf(c3, 1, [winners.first]),
        status: ClaimStatus.confirmed,
      ),
    ];
    final r = audit.audit(game: g, cards: cards, claims: claims);
    for (final c in r) {
      if (c.title.startsWith('Azarão')) continue;
      expect(c.ok, isTrue, reason: '${c.title}: ${c.result}');
    }
    expect(r.firstWhere((c) => c.title.startsWith('Pedidos')).result, '3/3');
  });

  test('a claim for a prize later sent to the final draw still checks', () {
    // Alice won Horizontal, later swapped it for Vertical: Horizontal went to
    // the final draw. Her Horizontal BINGO was valid when she called it, even
    // though the prize sits in the final-draw list at the end of the game.
    final full = makeGame(seed: drawSeed, cardsHash: hash, draws: seq);
    List<int> marksAt(int n) {
      final drawn = seq.take(n).toSet();
      return [
        for (final (i, id) in cards[0].cells.indexed)
          if (id != null && drawn.contains(id)) i,
      ];
    }

    ClaimVerdict verdictOf(Claim c, Game g) => const BingoVerifier()
        .verify(
          game: g,
          claim: c,
          card: cards[0],
          expectedCard: cards[0],
          history: const [],
        )
        .verdict;

    int firstValid(PrizeId prize) {
      for (var n = 1; n <= seq.length; n++) {
        final c = makeClaim(drawIndex: n, prizeId: prize, marked: marksAt(n));
        if (verdictOf(c, full) == ClaimVerdict.valid) return n;
      }
      return -1;
    }

    final h = firstValid(p1.id);
    final v = firstValid(p2.id);
    expect([h, v], everyElement(greaterThan(0)));
    final x = (h > v ? h : v) + 1;
    final c1 = makeClaim(drawIndex: h, marked: marksAt(h));
    final c2 = makeClaim(
      id: 'c2',
      drawIndex: x,
      prizeId: p2.id,
      marked: marksAt(x),
    );
    final g = full.copyWith(
      winners: [
        Winner(prizeId: p2.id, uid: const UserId('alice'), drawIndex: x),
        Winner(
          prizeId: p1.id,
          uid: const UserId('bob'),
          drawIndex: seq.length,
          raffled: true,
        ),
      ],
      finalRaffle: [p1.id],
    );
    final claims = [
      c1.copyWith(verdict: verdictOf(c1, full), status: ClaimStatus.confirmed),
      c2.copyWith(
        verdict: verdictOf(c2, full),
        status: ClaimStatus.confirmed,
        releasePrizeId: p1.id,
      ),
    ];
    expect(claims.map((c) => c.verdict), everyElement(ClaimVerdict.valid));
    final r = audit.audit(game: g, cards: cards, claims: claims);
    expect(r.firstWhere((c) => c.title.startsWith('Pedidos')).result, '2/2');
    expect(r.firstWhere((c) => c.title.startsWith('Prêmios')).result, '2/2');
  });

  test('the same winner recorded twice fails the prize check', () {
    final w = Winner(
      prizeId: p1.id,
      uid: const UserId('alice'),
      drawIndex: 40,
      raffled: true,
    );
    final r = audit.audit(
      game: finished().copyWith(winners: [w, w], finalRaffle: [p1.id]),
      cards: cards,
      claims: const [],
    );
    expect(r.firstWhere((c) => c.title.startsWith('Prêmios')).result, '0/2');
  });

  test('wrong stored verdict is detected', () {
    final claim = makeClaim(drawIndex: 40, verdict: ClaimVerdict.valid);
    final r = audit.audit(game: finished(), cards: cards, claims: [claim]);
    expect(r.firstWhere((c) => c.title.startsWith('Pedidos')).ok, isFalse);
  });

  group('prize limit and the final draw', () {
    String limitResult(List<Winner> winners, {List<PrizeId> list = const []}) =>
        audit
            .audit(
              game: finished().copyWith(
                winners: winners,
                prizePolicy: const PrizePolicy(),
                finalRaffle: list,
              ),
              cards: cards,
              claims: const [],
            )
            .firstWhere((c) => c.title.startsWith('Limite'))
            .result;

    Winner w(String p, String u, {bool raffled = false}) => Winner(
      prizeId: PrizeId(p),
      uid: UserId(u),
      drawIndex: 10,
      raffled: raffled,
    );

    test('a prize won in the final draw does not count', () {
      expect(
        limitResult(
          [w('p1', 'alice'), w('p2', 'bob'), w('p3', 'alice', raffled: true)],
          list: const [PrizeId('p3')],
        ),
        '2/2',
      );
    });

    test('over the limit without the final draw fails', () {
      expect(limitResult([w('p1', 'alice'), w('p3', 'alice')]), '0/1');
    });
  });
}
