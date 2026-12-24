import 'package:flutter/widgets.dart' show StringCharacters;

enum MemoryCategory {
  staticFact('STATIC_FACT', 'Fact'),
  expiryDoc('EXPIRY_DOC', 'Document'),
  subscription('SUBSCRIPTION', 'Subscription'),
  measurement('MEASUREMENT', 'Measurement'),
  other('OTHER', 'Other');

  const MemoryCategory(this.dbValue, this.label);

  final String dbValue;
  final String label;

  static MemoryCategory fromDb(String? v) =>
      values.firstWhere((c) => c.dbValue == v, orElse: () => MemoryCategory.staticFact);
}

class MetaEntry {
  const MetaEntry({required this.id, required this.key, required this.value});

  final String id;
  final String key;
  final String value;

  MetaEntry copyWith({String? key, String? value}) =>
      MetaEntry(id: id, key: key ?? this.key, value: value ?? this.value);
}

/// A file kept with an item: a photo or a PDF.
class Attachment {
  const Attachment({required this.id, required this.filePath, required this.mimeType, this.name});

  static const pdfType = 'application/pdf';

  final String id;

  /// Path of the AES-GCM encrypted blob inside the app sandbox. Empty while
  /// a file another phone added is still on its way (photo_sync.dart).
  final String filePath;
  final String mimeType;

  /// A PDF's own file name, so several can be told apart. Null for photos,
  /// and as private as the file: shown only where the item's details are.
  final String? name;

  /// Synced from another phone and not downloaded yet.
  bool get isPending => filePath.isEmpty;

  bool get isPdf => mimeType == pdfType;

  Attachment withName(String? name) => Attachment(id: id, filePath: filePath, mimeType: mimeType, name: name);

  /// The name kept for a picked file: its last path part, on one line, and
  /// no longer than a name needs to be. Null when nothing is left.
  static String? cleanName(String? raw) {
    if (raw == null) return null;
    var name = raw.split(RegExp(r'[/\\]')).last;
    // Control characters, and the marks that flip text direction: a name must
    // never read as something it isn't.
    name = name.replaceAll(RegExp(r'[\u0000-\u001f\u007f-\u009f\u200e\u200f\u202a-\u202e\u2066-\u2069]'), ' ');
    name = name.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (name.isEmpty) return null;
    if (name.length <= maxNameLength) return name;
    final dot = name.lastIndexOf('.');
    final ext = dot > 0 && name.length - dot <= 6 ? name.substring(dot) : '';
    final stem = cutText(name.substring(0, name.length - ext.length), maxNameLength - ext.length - 1);
    return '${stem.trimRight()}…$ext';
  }

  static const maxNameLength = 120;
}

/// The start of [text], at most [max] long. Cut between whole characters, so
/// an emoji or an accent is never cut in half (#84).
String cutText(String text, int max) {
  if (text.length <= max) return text;
  var end = 0;
  for (final c in text.characters) {
    if (end + c.length > max) break;
    end += c.length;
  }
  return text.substring(0, end);
}

/// [text] with hyphenated words as one, to search by: "Wi-Fi" as "WiFi".
/// Covers the hyphens a keyboard or a scanned page can hold.
String withoutHyphens(String text) => text.replaceAll(_hyphenInWordRe, '');

final _hyphenInWordRe = RegExp('(?<=[\\p{L}\\p{N}])[-\u2010\u2011](?=[\\p{L}\\p{N}])', unicode: true);

/// What to call an item's files: by what's among them.
String filesTitle(Iterable<Attachment> files) {
  final pdfs = files.where((a) => a.isPdf).length;
  if (pdfs == 0) return 'Photos';
  if (pdfs < files.length) return 'Photos & PDFs';
  return pdfs == 1 ? 'PDF' : 'PDFs';
}

class Reminder {
  const Reminder({
    required this.id,
    required this.memoryId,
    required this.notificationId,
    required this.scheduledFor,
    required this.offsetDays,
  });

  final String id;
  final String memoryId;
  final String notificationId;
  final DateTime scheduledFor;
  final int offsetDays;
}

enum TagKind {
  person('PERSON'),
  tag('TAG');

  const TagKind(this.dbValue);
  final String dbValue;

  static TagKind fromDb(String? v) => v == 'PERSON' ? TagKind.person : TagKind.tag;
}

/// A person ("Mom", "Joe") or a free-form tag ("car", "home") on memories.
class Tag {
  const Tag({required this.id, required this.name, required this.kind, this.emoji, this.uses = 0});

  final String id;
  final String name;
  final TagKind kind;

  /// Legacy per-tag emoji (kept for older items; the UI uses monograms).
  final String? emoji;

  /// Number of memories using it (only filled when listing tags).
  final int uses;

  bool get isPerson => kind == TagKind.person;
  String get label => isPerson ? name : '#$name';

  /// One or two letters for a monogram avatar ("Mom" → "M", "Mary Jane" → "MJ").
  String get initials {
    final parts = name.trim().split(RegExp(r'\s+')).where((p) => p.isNotEmpty).toList();
    if (parts.isEmpty) return '?';
    if (parts.length == 1) return parts.first.characters.first.toUpperCase();
    return (parts[0].characters.first + parts[1].characters.first).toUpperCase();
  }

  bool sameAs(Tag o) => kind == o.kind && name.toLowerCase() == o.name.toLowerCase();

  Tag copyWith({String? name, String? emoji, bool clearEmoji = false}) =>
      Tag(id: id, name: name ?? this.name, kind: kind, emoji: clearEmoji ? null : (emoji ?? this.emoji), uses: uses);
}

enum Recurrence {
  none('NONE', 'Never'),
  weekly('WEEKLY', 'Weekly'),
  monthly('MONTHLY', 'Monthly'),
  quarterly('QUARTERLY', 'Every 3 months'),
  halfYearly('HALF_YEARLY', 'Every 6 months'),
  yearly('YEARLY', 'Yearly');

  const Recurrence(this.dbValue, this.label);

  final String dbValue;
  final String label;

  static Recurrence fromDb(String? v) => values.firstWhere((r) => r.dbValue == v, orElse: () => Recurrence.none);

  /// Day offsets for reminders. Repeating things get fewer, closer nudges.
  List<int> get reminderOffsets => switch (this) {
    none => const [90, 30, 7, 1, 0],
    yearly || halfYearly => const [30, 7, 1, 0],
    quarterly => const [7, 1, 0],
    monthly => const [3, 1, 0],
    weekly => const [1, 0],
  };

  /// Months from one repeat to the next. 0 for the ones not counted in months.
  int get months => switch (this) {
    none || weekly => 0,
    monthly => 1,
    quarterly => 3,
    halfYearly => 6,
    yearly => 12,
  };

  /// About how many days one round lasts, to show how far along it is.
  int get days => switch (this) {
    weekly => 7,
    monthly => 31,
    quarterly => 92,
    halfYearly => 184,
    none || yearly => 365,
  };
}

/// The same calendar day in [year]/[month], clamped (Jan 31 → Feb 28).
DateTime _clampedDay(int year, int month, int day) {
  final last = DateTime(year, month + 1, 0).day;
  return DateTime(year, month, day > last ? last : day);
}

/// Calendar days from [from] to [to]. Counted in UTC: where the clocks change,
/// a local day isn't always 24 hours, and a short one would count as none.
int daysBetween(DateTime from, DateTime to) =>
    DateTime.utc(to.year, to.month, to.day).difference(DateTime.utc(from.year, from.month, from.day)).inDays;

/// First occurrence of [anchor] repeating by [r] that falls on or after [from].
DateTime occurrenceOnOrAfter(DateTime anchor, Recurrence r, DateTime from) {
  final a = DateTime(anchor.year, anchor.month, anchor.day);
  final f = DateTime(from.year, from.month, from.day);
  if (r == Recurrence.none || !a.isBefore(f)) return a;
  if (r == Recurrence.weekly) {
    return DateTime(a.year, a.month, a.day + (daysBetween(a, f) + 6) ~/ 7 * 7);
  }
  // Always counted from the first date, so the 31st comes back after a short
  // month.
  final gone = (f.year - a.year) * 12 + f.month - a.month;
  final rounds = gone ~/ r.months * r.months;
  final d = _clampedDay(a.year, a.month + rounds, a.day);
  return d.isBefore(f) ? _clampedDay(a.year, a.month + rounds + r.months, a.day) : d;
}

/// App-wide reminder defaults (set in onboarding and in Settings).
class ReminderDefaults {
  const ReminderDefaults({this.offsets = standardOffsets, this.minutes = 9 * 60});

  /// Days before a one-off date. Repeating dates use their own cadence.
  final List<int> offsets;

  /// Time of day, minutes after midnight.
  final int minutes;

  static const standardOffsets = [90, 30, 7, 1, 0];

  /// The lead times people can pick from, in days.
  static const choices = [0, 1, 3, 7, 14, 30, 90, sixMonths, nineMonths];

  /// Months differ in length, so these are the longest six and nine months
  /// get: a "6 months" reminder never comes after the day itself.
  static const sixMonths = 184;
  static const nineMonths = 276;

  @override
  bool operator ==(Object other) =>
      other is ReminderDefaults && other.minutes == minutes && other.offsets.join(',') == offsets.join(',');

  @override
  int get hashCode => Object.hash(minutes, offsets.join(','));
}

/// "on the day", "1 day", "1 week"… for a reminder offset.
String offsetLabel(int days) => switch (days) {
  0 => 'On the day',
  1 => '1 day before',
  7 => '1 week before',
  14 => '2 weeks before',
  30 => '1 month before',
  90 => '3 months before',
  ReminderDefaults.sixMonths => '6 months before',
  ReminderDefaults.nineMonths => '9 months before',
  _ => '$days days before',
};

String offsetShort(int days) => switch (days) {
  0 => 'on the day',
  1 => '1 day',
  7 => '1 week',
  14 => '2 weeks',
  30 => '1 month',
  90 => '3 months',
  ReminderDefaults.sixMonths => '6 months',
  ReminderDefaults.nineMonths => '9 months',
  _ => '$days days',
};

String timeLabel(int minutes) {
  final h = minutes ~/ 60, m = minutes % 60;
  return '${h.toString().padLeft(2, '0')}:${m.toString().padLeft(2, '0')}';
}

/// Documents that stop being useful well before the date printed on them, so
/// they need renewing early.
enum TravelDoc {
  passport,
  visa;

  /// Which one an item is, going by its title: its notes may only mention one
  /// ("Flight to Rome. Bring passport"). Null for anything else.
  ///
  /// A bank card can be "Visa" too, so [details] (its notes, detail names and
  /// any card number) rule that out. Null as well when they say the date is
  /// already the one to renew by ("Renew passport by 5 Oct"), not when it
  /// expires.
  static TravelDoc? of(String title, {String details = ''}) {
    if (_aboutTravelDocRe.hasMatch(title)) return null;
    // A "visit visa" is a kind of visa, not somewhere to be.
    if (DateKind.soundsLikeAppointment(title.replaceAll(_visitVisaRe, 'visa'))) return null;
    if (_renewByGivenRe.hasMatch(details) && !DateKind._runsOutRe.hasMatch(details)) return null;
    if (_passportRe.hasMatch(title)) return passport;
    if (_visaRe.hasMatch(title) && !_bankCardRe.hasMatch(title) && !_bankCardRe.hasMatch(details)) return visa;
    return null;
  }

  static final _passportRe = RegExp(r'\bpassports?\b', caseSensitive: false);
  static final _visaRe = RegExp(r'\be?-?visas?\b', caseSensitive: false);
  static final _visitVisaRe = RegExp(r'\bvisit\s+visas?\b', caseSensitive: false);

  /// "Passport due 5 Oct", "Visa renewal deadline is 5 Oct", "Renew my passport
  /// by 5 Oct", "To be renewed by 5 Oct". Only with a date right after: "Renew
  /// online" says nothing. Nor does "Renewed on 1 Jan": that's been done.
  static final _renewByGivenRe = RegExp(
    r'\b(?:(?:passports?|visas?)(?:\s+(?:is|renewal))*\s+(?:due|deadline)|'
    r'(?:renew(?:al)?|(?:be|get|have\s+(?:it|this|them))\s+renewed)\b[^.\n]{0,30}\b(?:by|before|due|on|deadline))\b'
    r'[^.\n]{0,20}?(?:\d|\b(?:jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec|next|tomorrow))',
    caseSensitive: false,
  );

  /// Something to do with one, or a pet's: not the document itself.
  static final _aboutTravelDocRe = RegExp(
    r'\b(appointments?|interviews?|applications?|apply|slots?|photos?|pictures?|fees?|payments?|office|cent(?:re|er)|'
    r'pick\s?-?up|collect(?:ion)?|renew(?:al|als|ed|ing)?|due|deadline|cover|holder|wallet|pets?|dogs?|cats?|puppy|'
    r'kitten)\b',
    caseSensitive: false,
  );
  static final _bankCardRe = RegExp(
    r'\b(cards?|credit|debit|prepaid|cvv|cvc|bank|valid\s+thru)\b|'
    '${_cardNumberRe.pattern}',
    caseSensitive: false,
  );
  static final _cardNumberRe = RegExp(r'\b(?:\d{4}[ -]?){3}\d{4}\b');

  /// The day to have it renewed by.
  ///
  /// Many countries turn away a passport with under six months left, counted
  /// in calendar months. A visa has no such rule, but offices take weeks, and
  /// most take applications about three months ahead.
  DateTime renewBy(DateTime expiry) => switch (this) {
    passport => _clampedDay(expiry.year, expiry.month - 6, expiry.day),
    visa => DateTime(expiry.year, expiry.month, expiry.day - 90),
  };

  /// Reminders it gets on top of the usual ones: one with time to get it
  /// done, and one as [renewBy] arrives.
  List<int> get earlyOffsets => switch (this) {
    passport => const [ReminderDefaults.nineMonths, ReminderDefaults.sixMonths],
    visa => const [ReminderDefaults.sixMonths, 90],
  };
}

/// What an item's date means, which decides the words around it.
enum DateKind {
  /// It runs out or renews: "Expires 5 Oct".
  expiry,

  /// To be paid or done by then: "Due 5 Oct".
  due,

  /// It just happens that day: an appointment, a flight, a birthday.
  event;

  /// Going by the words in an item's [title] and [notes], then its [category].
  /// The notes of a scanned page say all sorts, so only the clearest words
  /// count there.
  static DateKind of(String title, {String notes = '', required MemoryCategory category}) {
    final all = '$title\n$notes';
    if (_occasionRe.hasMatch(all)) return event;
    if (_runsOutRe.hasMatch(all)) return expiry;
    // A lease's rent is due, but the lease itself ends.
    if (_renewable(title) && !soundsLikeAppointment(title) && _endsRe.hasMatch(all)) return expiry;
    if (_dueRe.hasMatch(all)) return due;
    // "Visa appointment" is about the appointment, "Phone bill" the bill.
    if (soundsLikeAppointment(title)) return event;
    if (_billRe.hasMatch(title)) return due;
    if (category == MemoryCategory.subscription || _documentRe.hasMatch(title)) return expiry;
    if (category == MemoryCategory.other || _outingRe.hasMatch(title)) return event;
    return expiry;
  }

  /// Somewhere to be, someone to talk to, or something beginning.
  static bool soundsLikeAppointment(String title) => _appointmentRe.hasMatch(title);

  /// Whether a due date is a document's, which gets renewed, not a bill's.
  static bool _renewable(String title) => _documentRe.hasMatch(title) && !_billRe.hasMatch(title);

  static final _runsOutRe = RegExp(
    r'\b(exp(?:iry|ire[sd]?|iring|iration)|valid\s+(?:until|till|thru|through|up\s*to|to)|renews|best\s+before|use\s+by)\b',
    caseSensitive: false,
  );

  /// Said of a document, these mean its own date is when it runs out.
  static final _endsRe = RegExp(r'\b(end(?:s\s+on|\s+date)|rent(?:\s+is)?\s+due)\b', caseSensitive: false);
  static final _dueRe = RegExp(r'\b(due(?!\s+to\b)|overdue|deadline)\b', caseSensitive: false);
  static final _appointmentRe = RegExp(
    r'\b(appointments?|appts?|meetings?|interviews?|calls?(?!\s+of\b)|visits?|sessions?|class(?:es)?|check-?\s?ups?|'
    r'pick-?\s?ups?|reservations?|starts|begins)\b',
    caseSensitive: false,
  );

  /// "Pay" only as the first word ("Apple Pay"), and not Bill the person.
  static final _billRe = RegExp(
    r'^pay\b|\b((?<!\b(?:with|and|for|to)\s)bills?|rent(?!\s+(?:an?|the)\b)|emis?|(?:re)?payments?|fees?|tax(?:es)?|'
    r'instal?lments?|loans?|owe[sd]?)\b',
    caseSensitive: false,
  );
  static final _documentRe = RegExp(
    r"\b(passport|licen[cs]e|visa|insurance|policy|registration|warranty|guarantee|permit|certificate|lease|contract|"
    r'membership|subscription|aadhaar|puc|(?:id|credit|debit|library|gift|travel)\s+card|'
    r'(?:bus|train|metro|parking|travel|season)\s+pass)\b',
    caseSensitive: false,
  );
  static final _outingRe = RegExp(
    r'\b(flights?|trains?|bus|trips?|holidays?|vacation|party|wedding|concert|exams?|match|dinner|lunch|breakfast|'
    r'dentist|doctor|haircut|vet|movie|festival|conference|webinar|ceremony|graduation|delivery|surgery)\b',
    caseSensitive: false,
  );
}

final _occasionRe = RegExp(r"\b(birthday|bday|b'day|anniversary)\b", caseSensitive: false);
final _birthdayRe = RegExp(r"\b(birthday|bday|b'day)\b", caseSensitive: false);

class Memory {
  const Memory({
    required this.id,
    required this.title,
    this.rawContent = '',
    this.category = MemoryCategory.staticFact,
    this.isSensitive = false,
    this.expiryDate,
    this.recurrence = Recurrence.none,
    this.reminderOffsets,
    this.reminderMinutes,
    this.remind = true,
    this.isArchived = false,
    this.isProfile = false,
    required this.createdAt,
    required this.updatedAt,
    this.metadata = const [],
    this.attachments = const [],
    this.tags = const [],
  });

  final String id;
  final String title;
  final String rawContent;
  final MemoryCategory category;
  final bool isSensitive;

  /// The date the user entered. For repeating items this is the anchor (e.g.
  /// a birthday, possibly in a past year); see [nextDate] for the countdown.
  final DateTime? expiryDate;
  final Recurrence recurrence;

  /// Custom lead times in days; null means "use the defaults".
  final List<int>? reminderOffsets;

  /// Custom time of day (minutes after midnight); null means the default.
  final int? reminderMinutes;

  /// False mutes every reminder for this item.
  final bool remind;
  final bool isArchived;

  /// A person's profile: the one hidden item that holds a person's photo and
  /// keeps someone added from the People row in the vault before anything
  /// else mentions them. It's tagged with that person and synced, backed up
  /// and restored like any item, but never listed, counted or searched.
  final bool isProfile;
  final DateTime createdAt;
  final DateTime updatedAt;
  final List<MetaEntry> metadata;
  final List<Attachment> attachments;
  final List<Tag> tags;

  List<Tag> get people => tags.where((t) => t.isPerson).toList();
  List<Tag> get plainTags => tags.where((t) => !t.isPerson).toList();

  bool get hasExpiry => expiryDate != null;
  bool get isRecurring => hasExpiry && recurrence != Recurrence.none;

  /// Birthdays and anniversaries get party copy instead of "expires".
  bool get isOccasion => _occasionRe.hasMatch(title) || _occasionRe.hasMatch(rawContent);

  /// Whether its date is an expiry, a due date, or a day something happens.
  /// A passport or visa runs out, whatever its notes mention.
  DateKind get dateKind =>
      travelDoc != null ? DateKind.expiry : DateKind.of(title, notes: rawContent, category: category);

  /// Whether "Renewed it" makes sense: a one-off date that runs out.
  bool get canRenew =>
      hasExpiry &&
      !isRecurring &&
      switch (dateKind) {
        DateKind.expiry => true,
        DateKind.due => DateKind._renewable(title),
        DateKind.event => false,
      };

  /// What kind of item this reads as: "Occasion" for a birthday or an
  /// anniversary, else its category. The same word on every card.
  String get kindLabel => isOccasion ? 'Occasion' : category.label;

  /// The clock countdowns go by. Swapped out in tests.
  static DateTime Function() clock = DateTime.now;

  static DateTime get _today {
    final now = clock();
    return DateTime(now.year, now.month, now.day);
  }

  /// Whether this is a passport or a visa. Null when it repeats, or has no date.
  TravelDoc? get travelDoc => !hasExpiry || isRecurring
      ? null
      : TravelDoc.of(
          title,
          // Detail names, and a value only when it's a card number: "Sponsor:
          // Axis Bank" doesn't make a work visa a bank card.
          details: [
            rawContent,
            for (final e in metadata) ...[e.key, ?TravelDoc._cardNumberRe.stringMatch(e.value)],
          ].join(' '),
        );

  /// The day a passport or visa should be renewed by, ahead of its expiry.
  DateTime? get renewBy {
    final doc = travelDoc;
    if (doc == null) return null;
    final by = doc.renewBy(expiryDate!);
    // A visa for one trip starts with that or less, 90 days being the usual
    // stay. It's never renewed.
    if (doc == TravelDoc.visa && daysBetween(createdAt, by) <= 0) return null;
    return by;
  }

  /// [renewBy] is still ahead, so it's the date to count down to.
  bool get isRenewalAhead {
    final by = renewBy;
    return by != null && !by.isBefore(_today);
  }

  /// [renewBy] has gone by and the document hasn't run out yet.
  bool get isRenewalLate {
    final by = renewBy;
    return by != null && by.isBefore(_today) && (daysLeft ?? -1) >= 0;
  }

  /// Late for a renewal while the expiry still looks far off. Once that's
  /// close, its own countdown says enough.
  bool get needsRenewalNow => isRenewalLate && urgencyFor(daysLeft!) == Urgency.chill;

  /// The date to act on next: [renewBy] while it's ahead, else [nextDate].
  DateTime? get dueDate => isRenewalAhead ? renewBy : nextDate;

  /// Whole days until [dueDate].
  int? get dueIn {
    final d = dueDate;
    return d == null ? null : daysBetween(_today, d);
  }

  /// The date to count down to: the expiry itself, or the next repeat.
  DateTime? get nextDate {
    final e = expiryDate;
    if (e == null) return null;
    return occurrenceOnOrAfter(e, recurrence, _today);
  }

  /// The next [count] occurrences from today (just one for one-off dates).
  List<DateTime> upcomingDates(int count) {
    final e = expiryDate;
    if (e == null) return const [];
    if (!isRecurring) return [DateTime(e.year, e.month, e.day)];
    final out = <DateTime>[];
    var from = _today;
    while (out.length < count) {
      final d = occurrenceOnOrAfter(e, recurrence, from);
      out.add(d);
      from = DateTime(d.year, d.month, d.day + 1);
    }
    return out;
  }

  /// Lead times a passport or visa gets on top of the app defaults.
  List<int> get earlyOffsets => renewBy == null ? const [] : travelDoc!.earlyOffsets;

  /// The lead times that actually apply, given the app defaults.
  List<int> effectiveOffsets(ReminderDefaults d) {
    if (!remind || !hasExpiry) return const [];
    final list = reminderOffsets ?? (isRecurring ? recurrence.reminderOffsets : [...earlyOffsets, ...d.offsets]);
    return (list.toSet().toList()..sort((a, b) => b.compareTo(a)));
  }

  int effectiveMinutes(ReminderDefaults d) => reminderMinutes ?? d.minutes;

  /// "1 week, 1 day & on the day · 09:00", or "Reminders off".
  String reminderSummary(ReminderDefaults d) {
    if (!remind) return 'Reminders off';
    final list = effectiveOffsets(d);
    if (list.isEmpty) return 'No reminders';
    final parts = list.map(offsetShort).toList();
    final joined = parts.length == 1 ? parts.first : '${parts.sublist(0, parts.length - 1).join(', ')} & ${parts.last}';
    return '${isRecurring ? '${recurrence.label} · ' : ''}$joined · ${timeLabel(effectiveMinutes(d))}';
  }

  /// Whole days until [nextDate], relative to the local calendar day.
  int? get daysLeft {
    final next = nextDate;
    return next == null ? null : daysBetween(_today, next);
  }

  Urgency? get urgency {
    final d = daysLeft;
    if (d == null) return null;
    final u = urgencyFor(d, recurring: isRecurring);
    // A renewal asks for attention, but only the expiry itself is ever red.
    if (u == Urgency.chill && (isRenewalLate || (isRenewalAhead && urgencyFor(dueIn!) != Urgency.chill))) {
      return Urgency.soon;
    }
    return u;
  }

  /// "turns 28" / "8 years" when a yearly date has a real starting year.
  String? get milestone {
    final e = expiryDate, next = nextDate;
    if (recurrence != Recurrence.yearly || e == null || next == null) return null;
    final years = next.year - e.year;
    if (years <= 0 || years > 130) return null;
    return _birthdayRe.hasMatch('$title $rawContent') ? 'turns $years' : '$years ${years == 1 ? 'year' : 'years'}';
  }

  /// The single most useful value to show on a micro-card.
  MetaEntry? get headline => details.firstOrNull;

  /// The details that say something. Templates used to save their blank ones,
  /// which look like a hidden value on a private item (#87).
  List<MetaEntry> get details => [
    for (final e in metadata)
      if (e.value.trim().isNotEmpty) e,
  ];

  Memory copyWith({
    String? title,
    String? rawContent,
    MemoryCategory? category,
    bool? isSensitive,
    DateTime? expiryDate,
    bool clearExpiry = false,
    Recurrence? recurrence,
    List<int>? reminderOffsets,
    bool clearReminderOffsets = false,
    int? reminderMinutes,
    bool clearReminderMinutes = false,
    bool? remind,
    bool? isArchived,
    bool? isProfile,
    DateTime? updatedAt,
    List<MetaEntry>? metadata,
    List<Attachment>? attachments,
    List<Tag>? tags,
  }) => Memory(
    id: id,
    title: title ?? this.title,
    rawContent: rawContent ?? this.rawContent,
    category: category ?? this.category,
    isSensitive: isSensitive ?? this.isSensitive,
    expiryDate: clearExpiry ? null : (expiryDate ?? this.expiryDate),
    recurrence: recurrence ?? this.recurrence,
    reminderOffsets: clearReminderOffsets ? null : (reminderOffsets ?? this.reminderOffsets),
    reminderMinutes: clearReminderMinutes ? null : (reminderMinutes ?? this.reminderMinutes),
    remind: remind ?? this.remind,
    isArchived: isArchived ?? this.isArchived,
    isProfile: isProfile ?? this.isProfile,
    createdAt: createdAt,
    updatedAt: updatedAt ?? this.updatedAt,
    metadata: metadata ?? this.metadata,
    attachments: attachments ?? this.attachments,
    tags: tags ?? this.tags,
  );
}

/// Urgency buckets used for colouring countdowns across the app.
enum Urgency { expired, urgent, soon, chill }

/// Repeating dates never expire and only turn red in the last few days.
Urgency urgencyFor(int daysLeft, {bool recurring = false}) {
  if (daysLeft < 0) return Urgency.expired;
  if (daysLeft <= (recurring ? 3 : 14)) return Urgency.urgent;
  if (daysLeft <= (recurring ? 21 : 60)) return Urgency.soon;
  return Urgency.chill;
}

String countdownLabel(int days, {bool recurring = false, DateKind kind = DateKind.expiry}) {
  if (recurring || kind == DateKind.event) {
    if (days < -1) return '${-days}d ago';
    if (days == -1) return 'Yesterday';
    if (days == 0) return 'Today!';
    if (days == 1) return 'Tomorrow!';
    return 'In $days days';
  }
  if (kind == DateKind.due && days <= 0) {
    if (days == 0) return 'Due today!';
    return days == -1 ? 'Due yesterday' : '${-days}d overdue';
  }
  if (days < -1) return 'Expired ${-days}d ago';
  if (days == -1) return 'Expired yesterday';
  if (days == 0) return 'Expires today!';
  if (days == 1) return 'Tomorrow!';
  return '$days days left';
}

extension MemoryCountdown on Memory {
  /// e.g. "In 5 days", "Tomorrow!", "12 days left", "Expired 3d ago", and
  /// "20 days to renew" for a passport.
  String get countdownText {
    if (daysLeft == null) return '';
    if (needsRenewalNow) return 'Renew now';
    if (!isRenewalAhead) return countdownLabel(daysLeft!, recurring: isRecurring, kind: dateKind);
    final d = dueIn!;
    return d == 0 ? 'Renew today!' : '$d ${d == 1 ? 'day' : 'days'} to renew';
  }

  /// [countdownText] for a list row, where the title needs the room.
  String get countdownShort => isRenewalAhead && dueIn! > 0 ? '${dueIn}d to renew' : countdownText;

  /// Words under a big countdown number, which counts [dueIn].
  String get countdownUnit {
    final d = dueIn ?? 0;
    if (isRenewalAhead) return d == 1 ? 'day to renew' : 'days to renew';
    if (d < 0) return d == -1 ? 'day ago' : 'days ago';
    if (isRecurring || dateKind == DateKind.event) return d == 1 ? 'day to go' : 'days to go';
    return d == 1 ? 'day left' : 'days left';
  }

  /// Screen-reader version of [countdownText]: no abbreviations or "!".
  String get spokenCountdown {
    final d = daysLeft;
    if (d == null) return '';
    if (isRenewalAhead) {
      return switch (dueIn!) {
        0 => 'renew by today',
        1 => 'renew by tomorrow',
        final n => '$n days to renew',
      };
    }
    if (needsRenewalNow) return 'renew now, expires in $d days';
    final kind = dateKind;
    if (d < 0) {
      final ago = d == -1 ? 'yesterday' : '${-d} days ago';
      return switch (kind) {
        DateKind.expiry => 'expired $ago',
        DateKind.due => 'was due $ago',
        DateKind.event => ago,
      };
    }
    final verb = switch (kind) {
      DateKind.expiry => isRecurring ? 'renews ' : 'expires ',
      DateKind.due => 'due ',
      DateKind.event => '',
    };
    if (d == 0) return '${verb}today';
    if (d == 1) return '${verb}tomorrow';
    return '${verb}in $d days';
  }

  /// e.g. "Expires 5 Oct 2026" or "Due 5 Oct 2026" ([_expiryCaption]). For a
  /// passport, "Renew by 5 Apr 2026" while that's ahead.
  String dateCaption(String Function(DateTime) format) =>
      isRenewalAhead ? 'Renew by ${format(renewBy!)}' : _expiryCaption(format);

  /// The expiry of a passport or visa, for beside [dateCaption] or a tag that
  /// says when to renew. Null for everything else, and once it has expired.
  String? renewalExpiry(String Function(DateTime) format) =>
      isRenewalAhead || isRenewalLate ? _expiryCaption(format) : null;

  /// Every date worth showing, the one to act on first.
  List<String> dateCaptions(String Function(DateTime) format) => [
    dateCaption(format),
    if (isRenewalAhead) _expiryCaption(format),
  ];

  /// Why it's worth renewing before it expires. Null when it isn't, or when
  /// it has already expired.
  String? get renewalNote => !isRenewalAhead && !isRenewalLate
      ? null
      : switch ((travelDoc!, isRenewalLate)) {
          (TravelDoc.passport, false) => 'Many countries want 6 months left on a passport.',
          (TravelDoc.passport, true) => 'Less than 6 months left. Many countries want more than that on a passport.',
          (TravelDoc.visa, false) => 'Visas can take weeks to renew, so start early.',
          (TravelDoc.visa, true) => 'Less than 3 months left. Visas can take weeks to renew.',
        };

  /// [renewalNote] with the day itself, while that's ahead: "Renew by 5 Apr
  /// 2026. Many countries want 6 months left on a passport."
  String? renewalText(String Function(DateTime) format) {
    final note = renewalNote;
    return note == null || !isRenewalAhead ? note : '${dateCaption(format)}. $note';
  }

  /// "Expires", "Renews" or "Due 5 Oct 2026", or just "24 Sep 2026" for a
  /// birthday or an appointment.
  String _expiryCaption(String Function(DateTime) format) {
    final d = nextDate;
    if (d == null) return '';
    final past = (daysLeft ?? 0) < 0;
    return switch (dateKind) {
      DateKind.event => format(d),
      DateKind.due => '${past ? 'Was due' : 'Due'} ${format(d)}',
      DateKind.expiry => '${isRecurring ? 'Renews' : (past ? 'Expired' : 'Expires')} ${format(d)}',
    };
  }
}
