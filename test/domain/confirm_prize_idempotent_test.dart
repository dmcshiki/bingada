// Report 2026-12-17: a prize listed twice on the result page. Recording the
// same winner twice (a repeated call) must not add a copy.
import 'package:flutter_test/flutter_test.dart';
import 'package:tokingo/core/types/ids.dart';
import 'package:tokingo/features/game/data/local/key_value_store.dart';
import 'package:tokingo/features/game/data/local/local_game_repository.dart';
import 'package:tokingo/features/game/domain/entities/game.dart';

import 'fixtures.dart';

void main() {
  test('confirmPrize ignores a winner already recorded', () async {
    final repo = LocalGameRepository(KeyValueStore.memory());
    final g = await repo.createGame(makeGame());
    const w = Winner(prizeId: PrizeId('p1'), uid: UserId('ana'), drawIndex: 9);
    await repo.confirmPrize(g.id, winners: const [w]);
    await repo.confirmPrize(g.id, winners: const [w]);
    final after = (await repo.getGame(g.id))!;
    expect(after.winnersOf(const PrizeId('p1')), hasLength(1));
    expect(after.currentPrizeIndex, 1);
  });

  test('confirmPrize still records another winner of the same prize', () async {
    final repo = LocalGameRepository(KeyValueStore.memory());
    final g = await repo.createGame(makeGame());
    Winner w(String u) =>
        Winner(prizeId: const PrizeId('p1'), uid: UserId(u), drawIndex: 9);
    await repo.confirmPrize(g.id, winners: [w('ana')]);
    await repo.confirmPrize(g.id, winners: [w('bia')]);
    expect(
      (await repo.getGame(g.id))!.winnersOf(const PrizeId('p1')),
      hasLength(2),
    );
  });
}
