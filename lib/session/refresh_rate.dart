/// The host enables experimental tiers only for measured high-refresh trials.
const highRefreshEnabled = bool.fromEnvironment('AEDUX_HIGH_REFRESH');

List<int> refreshTiers(Object? reported, {bool enabled = highRefreshEnabled}) {
  if (!enabled || reported is! List) return const [60];
  return [
    for (final tier in const [120, 90])
      if (reported.whereType<num>().any((hz) => (hz - tier).abs() <= 0.5)) tier,
    60,
  ];
}
