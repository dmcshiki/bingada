import 'package:flutter_test/flutter_test.dart';
import 'package:tokingo/core/types/ids.dart';
import 'package:tokingo/features/game/domain/entities/prize.dart';
import 'package:tokingo/features/game/domain/usecases/usecases.dart';
import 'package:tokingo/features/game/domain/services/card_generator.dart';
import 'package:tokingo/features/game/domain/services/nickname.dart';

import 'fixtures.dart';

void main() {
  group('Nickname.unique (round 2, 2.2)', () {
    test('keeps a free name', () {
      expect(Nickname.unique('Ana', ['Bia']), 'Ana');
    });
    test('case and spaces count as the same name', () {
      expect(Nickname.unique('Ana', ['ana ', 'Ana 2']), 'Ana 3');
    });
    test('suffix still fits the max length', () {
      final long = 'A' * Nickname.maxLength;
      final n = Nickname.unique(long, [long]);
      expect(n.length, lessThanOrEqualTo(Nickname.maxLength));
      expect(n.endsWith(' 2'), isTrue);
      expect(Nickname.validate(n), isNull);
    });
  });

  test('regenerateAll ignores tampered items (round 2, 2.1)', () {
    const gen = CardGenerator();
    const uid = UserId('cheater');
    final real = gen.generate(
      uid: uid,
      gameId: gameId,
      salt: salt,
      template: template,
    );
    // A card rewritten to numbers that never come out.
    final forged = real.copyWith(cells: [for (final _ in real.cells) null]);
    final out = gen.regenerateAll(
      stored: [forged],
      gameId: gameId,
      salt: salt,
      template: template,
    );
    expect(out.single.owner, uid);
    expect(out.single.cells, real.cells);
  });

  test('prize comes from drawn marks, not a stray corner mark', () {
    const corners = Prize(
      id: PrizeId('pc'),
      label: 'Cantos',
      pattern: PatternKind.corners,
      order: 0,
    );
    final card = const CardGenerator().generate(
      uid: const UserId('a'),
      gameId: gameId,
      salt: salt,
      template: template,
    );
    final g = makeGame(draws: [for (var i = 0; i < 5; i++) card.cells[i]!])
        .copyWith(prizes: const [corners, p1]);
    // Top row drawn and marked, plus the two bottom corners marked by
    // mistake (never drawn): corners look complete, horizontal is real.
    final marked = {0, 1, 2, 3, 4, 20, 24};
    expect(CallBingo.prizeFor(g, marked), corners.id);
    expect(CallBingo.prizeFor(g, marked, card: card), p1.id);
  });
}
