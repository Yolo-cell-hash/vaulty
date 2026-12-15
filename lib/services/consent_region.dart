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

/// Whether someone has to say yes before any usage data is sent.
///
/// Goes by the phone's [country] setting, and asks when there isn't one. That
/// setting often follows the language ("English (US)" on a phone in Berlin),
/// so a European [timeZone] means asking too. `Europe/` covers a few countries
/// that don't need it, and being asked there does no harm.
bool mustAskFirst({required String? country, required String? timeZone}) {
  if (country == null || country.isEmpty || _askCountries.contains(country.toUpperCase())) return true;
  return timeZone != null && (timeZone.startsWith('Europe/') || _askZones.contains(timeZone));
}
