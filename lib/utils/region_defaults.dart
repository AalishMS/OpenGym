/// What a new installation starts on where its device is set up, by ISO 3166
/// region code (`US`, `GB`). Both are only starting points: Settings changes
/// them, and a stored choice always wins (`SettingsProvider`).
library;

import 'weight_units.dart';

/// Regions that weigh in pounds: the United States, its territories and
/// Liberia.
const Set<String> _poundRegions = {
  'US', 'AS', 'GU', 'MP', 'PR', 'UM', 'VI', // The United States.
  'LR',
};

/// Regions whose calendars start on Sunday (Unicode CLDR 48, `weekData`).
const Set<String> _sundayRegions = {
  'AG', 'AS', 'BD', 'BR', 'BS', 'BT', 'BW', 'BZ', 'CA', 'CO', 'DM', 'DO', //
  'ET', 'GT', 'GU', 'HK', 'HN', 'ID', 'IL', 'IN', 'IS', 'JM', 'JP', 'KE',
  'KH', 'KR', 'LA', 'MH', 'MM', 'MO', 'MT', 'MX', 'MZ', 'NI', 'NP', 'PA',
  'PE', 'PH', 'PK', 'PR', 'PT', 'PY', 'SA', 'SG', 'SV', 'TH', 'TT', 'TW',
  'UM', 'US', 'VE', 'VI', 'WS', 'YE', 'ZA', 'ZW',
};

/// Regions whose calendars start on Saturday, from the same table.
const Set<String> _saturdayRegions = {
  'AF', 'BH', 'DJ', 'DZ', 'EG', 'IQ', 'IR', 'JO', 'KW', 'LY', 'OM', 'QA', //
  'SD', 'SY',
};

/// The unit people in [region] weigh in; kilograms when it is unknown.
String weightUnitForRegion(String? region) =>
    _poundRegions.contains(region?.toUpperCase())
        ? kWeightUnitLbs
        : kWeightUnitKg;

/// The weekday [region]'s calendars start on; Monday when it is unknown.
int weekStartForRegion(String? region) {
  final code = region?.toUpperCase();
  if (_sundayRegions.contains(code)) return DateTime.sunday;
  if (_saturdayRegions.contains(code)) return DateTime.saturday;
  return DateTime.monday;
}
