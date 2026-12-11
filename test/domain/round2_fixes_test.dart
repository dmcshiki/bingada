import 'package:flutter_test/flutter_test.dart';
import 'package:tokingo/core/types/ids.dart';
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
    final forged = real.copyWith(
      cells: [for (final _ in real.cells) null],
    );
    final out = gen.regenerateAll(
      stored: [forged],
      gameId: gameId,
      salt: salt,
      template: template,
    );
    expect(out.single.owner, uid);
    expect(out.single.cells, real.cells);
  });
}
