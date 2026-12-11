/// Nickname shown in a room. Short and only common characters: letters
/// (accents included), digits, space, dot, dash and underscore. The same
/// rule is enforced by firestore.rules (`nicknameOk`).
abstract final class Nickname {
  static const minLength = 2;
  static const maxLength = 20;

  static final _allowed = RegExp(r'^[\p{L}\p{N} ._-]+$', unicode: true);
  static final _bad = RegExp(r'[^\p{L}\p{N} ._-]', unicode: true);

  /// Trims and collapses inner spaces.
  static String normalize(String raw) =>
      raw.trim().replaceAll(RegExp(r'\s+'), ' ');

  /// Error message for the UI, or null when [raw] is a valid nickname.
  static String? validate(String raw) {
    final n = normalize(raw);
    if (n.length < minLength) return 'Use pelo menos $minLength caracteres.';
    if (n.length > maxLength) return 'Use no máximo $maxLength caracteres.';
    if (!_allowed.hasMatch(n)) {
      return 'Use só letras, números, espaço, ponto, hífen ou _.';
    }
    return null;
  }

  /// A valid default from an account name (first name, cleaned and cut).
  static String fromName(String name) {
    final first = normalize(name).split(' ').first.replaceAll(_bad, '');
    final cut = first.length > maxLength
        ? first.substring(0, maxLength)
        : first;
    return cut.length >= minLength ? cut : 'Jogador';
  }

  /// Same nickname for people: case and spaces around don't matter.
  static bool same(String a, String b) =>
      normalize(a).toLowerCase() == normalize(b).toLowerCase();

  /// [base] if no one in [taken] uses it, else `base 2`, `base 3`… (cut to
  /// fit [maxLength]), so two players never show the same name (round 2, 2.2).
  static String unique(String base, Iterable<String> taken) {
    bool used(String n) => taken.any((t) => same(t, n));
    if (!used(base)) return base;
    for (var i = 2; ; i++) {
      final suffix = ' $i';
      final head = base.length + suffix.length > maxLength
          ? base.substring(0, maxLength - suffix.length).trimRight()
          : base;
      final n = '$head$suffix';
      if (!used(n)) return n;
    }
  }
}
