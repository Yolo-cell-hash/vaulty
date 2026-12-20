/// Where people are asked before any usage data is sent: the EU and its
/// outermost regions, the rest of the EEA, the UK and its islands, and
/// Switzerland.
const _askCountries = {
  // EU
  'AT', 'BE', 'BG', 'HR', 'CY', 'CZ', 'DK', 'EE', 'FI', 'FR', 'DE', 'GR', 'HU', 'IE', 'IT', 'LV', 'LT', 'LU', 'MT', //
  'NL', 'PL', 'PT', 'RO', 'SK', 'SI', 'ES', 'SE',
  // Parts of EU countries with a code of their own
  'AX', 'GF', 'GP', 'MF', 'MQ', 'RE', 'YT', 'IC', 'EA',
  // EEA, Switzerland, UK
  'IS', 'LI', 'NO', 'SJ', 'CH', 'GB', 'GG', 'GI', 'IM', 'JE',
};

/// The same places, by the zones that don't start with `Europe/`.
const _askZones = {
  'Africa/Ceuta',
  'America/Cayenne',
  'America/Guadeloupe',
  'America/Marigot',
  'America/Martinique',
  'Arctic/Longyearbyen',
  'Asia/Famagusta',
  'Asia/Nicosia',
  'Atlantic/Azores',
  'Atlantic/Canary',
  'Atlantic/Madeira',
  'Atlantic/Reykjavik',
  'Indian/Mayotte',
  'Indian/Reunion',
};

/// When India starts asking first: 13 May 2027 00:00 IST, the day the consent
/// rules under India's DPDP Act take full effect. It goes by the date, not by
/// the app version, so a phone that hasn't updated still asks from then on.
final indiaAsksFrom = DateTime.utc(2027, 5, 12, 18, 30);

/// India, by region and by its zones. `Asia/Calcutta` is the old name, which
/// some phones still report.
const _indiaCountries = {'IN'};
const _indiaZones = {'Asia/Kolkata', 'Asia/Calcutta'};

/// Whether someone has to say yes before any usage data is sent.
///
/// Goes by the phone's [country] setting, and asks when there isn't one. That
/// setting often follows the language ("English (US)" on a phone in Berlin),
/// so a European [timeZone] means asking too. `Europe/` covers a few countries
/// that don't need it, and being asked there does no harm. India joins from
/// [indiaAsksFrom]; [now] is for tests and defaults to the current time.
bool mustAskFirst({required String? country, required String? timeZone, DateTime? now}) {
  final india = !(now ?? DateTime.now()).isBefore(indiaAsksFrom);
  final region = country?.toUpperCase();
  if (region == null || region.isEmpty || _askCountries.contains(region)) return true;
  if (india && _indiaCountries.contains(region)) return true;
  if (timeZone == null) return false;
  return timeZone.startsWith('Europe/') || _askZones.contains(timeZone) || (india && _indiaZones.contains(timeZone));
}
