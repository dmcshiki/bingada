import 'package:flutter/material.dart';
import 'package:tokingo/core/types/ids.dart';
import 'package:tokingo/core/ui/app_theme.dart';
import 'package:tokingo/features/game/domain/entities/claim.dart';
import 'package:tokingo/features/game/domain/entities/game.dart';
import 'package:tokingo/features/game/domain/entities/bingo_card.dart';
import 'package:tokingo/features/game/domain/services/prize_policy_evaluator.dart';
import 'package:tokingo/features/game/presentation/common/game_format.dart';

/// What a tied player at the limit risks: the prize in play, the one they
/// give up if they join and win, and where that one goes.
final class TieStakes {
  const TieStakes({
    required this.atStake,
    required this.giveUp,
    required this.giveUpGoesTo,
  });

  /// "Cheia (Cartela cheia)".
  final String atStake;

  /// "Vertical (Vertical)", or a generic text when they hold several and
  /// will pick which one (room limit over 1).
  final String giveUp;

  /// "vai para Ana" / "é sorteado entre Ana e Bia" / "vai para o sorteio
  /// final".
  final String giveUpGoesTo;

  static const _policy = PrizePolicyEvaluator();

  static TieStakes of({
    required Game game,
    required Claim claim,
    required List<Claim> claims,
    required List<Player> players,
  }) {
    String label(PrizeId id) {
      final p = prizeById(game, id);
      return p == null ? 'prêmio' : '${p.label} (${modalityName(p)})';
    }

    final options = _policy
        .releaseOptions(
          held: _policy.heldBy(claim.uid, game.winners, except: claim.prizeId),
          offer: claim.prizeId,
          policy: game.prizePolicy,
        )
        .where((p) => p != claim.prizeId)
        .toList();
    final giveUp = options.length == 1
        ? label(options.single)
        : 'um dos seus prêmios (você escolhe qual)';

    // Others in this tie who would have room for the prize given up.
    final target = options.length == 1 ? prizeById(game, options.single) : null;
    final names = <String>[];
    final seen = <UserId>{claim.uid};
    for (final c in claims) {
      if (c.prizeId != claim.prizeId ||
          c.drawIndex != claim.drawIndex ||
          !seen.add(c.uid) ||
          !(c.verdict == null || c.verdict == ClaimVerdict.valid) ||
          !const {
            ClaimStatus.pending,
            ClaimStatus.tied,
            ClaimStatus.awaitingChoice,
          }.contains(c.status)) {
        continue;
      }
      final room = target == null
          ? !_policy
                .releaseOptions(
                  held: _policy.heldBy(c.uid, game.winners),
                  offer: claim.prizeId,
                  policy: game.prizePolicy,
                )
                .isNotEmpty
          : _policy.isEligible(
              uid: c.uid,
              target: target,
              winners: game.winners,
              policy: game.prizePolicy,
            );
      if (room) names.add(playerName(players, c.uid).split(' ').first);
    }
    final goesTo = switch (names) {
      [] => 'vai para o sorteio final, entre todos os jogadores',
      [final one] => 'vai para $one, que bingou junto',
      _ =>
        'é sorteado entre ${names.sublist(0, names.length - 1).join(', ')} '
            'e ${names.last}',
    };
    return TieStakes(
      atStake: label(claim.prizeId),
      giveUp: giveUp,
      giveUpGoesTo: goesTo,
    );
  }
}

/// Box with the prize in play and the one given up, for the join/skip
/// question (player overlay and host tiebreak screen).
class TieStakesBox extends StatelessWidget {
  const TieStakesBox({required this.stakes, this.dark = false, super.key});

  final TieStakes stakes;

  /// On the navy tiebreak screen.
  final bool dark;

  @override
  Widget build(BuildContext context) {
    final fg = dark ? AppColors.white : AppColors.navy;
    Widget row(String kicker, String value, Color accent) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(kicker, style: AppText.kicker(color: accent)),
          const SizedBox(height: 2),
          Text(
            value,
            style: AppText.body(18, weight: FontWeight.w800, color: fg),
          ),
        ],
      ),
    );
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 520),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: dark
              ? AppColors.white.withValues(alpha: .10)
              : AppColors.navy.withValues(alpha: .05),
          borderRadius: BorderRadius.circular(16),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              row(
                'EM JOGO',
                stakes.atStake,
                dark ? AppColors.cyan : AppColors.primary,
              ),
              row(
                'SE ENTRAR E GANHAR, VOCÊ DEVOLVE',
                stakes.giveUp,
                AppColors.pink,
              ),
              Text(
                'O prêmio devolvido ${stakes.giveUpGoesTo}. '
                'Se pular, você continua com o que já tem.',
                style: AppText.body(15, color: fg, height: 1.4),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
