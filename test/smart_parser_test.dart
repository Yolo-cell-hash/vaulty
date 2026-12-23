import 'package:flutter_test/flutter_test.dart';
import 'package:vaulty/data/memory_repository.dart';
import 'package:vaulty/models/memory.dart';
import 'package:vaulty/services/smart_parser.dart';

void main() {
  final parser = SmartParser(now: DateTime(2026, 9, 23));

  String? field(ParsedCapture p, String key) => p.fields.where((f) => f.$1 == key).map((f) => f.$2).firstOrNull;

  test('spec example: car insurance with policy number', () {
    final p = parser.parseText('Car insurance expires Nov 12, Policy #9812');
    expect(p.title, 'Car Insurance');
    expect(p.expiry, DateTime(2026, 11, 12));
    expect(field(p, 'Policy #'), '9812');
    expect(p.category, MemoryCategory.expiryDoc);
  });

  test('month without year rolls to next occurrence', () {
    final p = parser.parseText('Gym membership renews March 3');
    expect(p.expiry, DateTime(2027, 3, 3));
    expect(p.category, MemoryCategory.subscription);
    expect(p.title, 'Gym Membership');
  });

  test('shoe size becomes a measurement', () {
    final p = parser.parseText("Mom's shoe size 7.5 US");
    expect(p.title, "Mom's Shoe Size");
    expect(field(p, 'Size'), '7.5 US');
    expect(p.category, MemoryCategory.measurement);
    expect(p.expiry, isNull);
  });

  test('colon pair with no prefix uses key as title', () {
    final p = parser.parseText('Living room paint: Benjamin Moore Chantilly Lace OC-65');
    expect(p.title, 'Living Room Paint');
    expect(field(p, 'Living Room Paint'), 'Benjamin Moore Chantilly Lace OC-65');
    expect(p.category, MemoryCategory.staticFact);
  });

  test('wifi password is sensitive', () {
    final p = parser.parseText('Home wifi password is sunshine22');
    expect(p.title, 'Home Wifi Password');
    expect(field(p, 'Password'), 'sunshine22');
    expect(p.isSensitive, isTrue);
  });

  group('secrets stay out of the title (#37)', () {
    test('wifi password with a place before the value', () {
      final p = parser.parseText('Wifi password at home is Sunflower-42');
      expect(p.title, 'Wifi Password At Home');
      expect(field(p, 'Password'), 'Sunflower-42');
      expect(p.isSensitive, isTrue);
      expect(p.title.toLowerCase(), isNot(contains('sunflower')));
    });

    test('password for an account with a colon', () {
      final p = parser.parseText('Password for my bank account: Hunter-2024');
      expect(field(p, 'Password'), 'Hunter-2024');
      expect(p.title.toLowerCase(), isNot(contains('hunter')));
    });

    test('a secret answer with no password word becomes a masked detail', () {
      final p = parser.parseText('Bank secret answer is fluffy');
      expect(p.title, 'Bank Secret Answer');
      expect(field(p, 'Secret'), 'fluffy');
      expect(p.isSensitive, isTrue);
    });

    test('pin keeps a word boundary', () {
      final p = parser.parseText('Pinkish wall paint from the hardware store');
      expect(p.fields.where((f) => f.$1 == 'PIN'), isEmpty);
    });

    test('a private line that holds no secret is left alone', () {
      final p = parser.parseText('Mom passport is in the top drawer');
      expect(p.fields.where((f) => f.$1 == 'Secret'), isEmpty);
      expect(p.title, contains('Drawer'));
    });

    test('every secret field value is kept out of the title', () {
      for (final line in [
        'Home wifi password is sunshine22',
        'Wifi password at home is Sunflower-42',
        'Office wifi password: tealDoor99',
        'Card pin 4321',
        'Visa cvv 987',
        'Router passcode is admin-777',
      ]) {
        final p = parser.parseText(line);
        final secrets = p.fields.where((f) => const {'Password', 'PIN', 'CVV', 'Secret'}.contains(f.$1));
        expect(secrets, isNotEmpty, reason: line);
        for (final (_, v) in secrets) {
          expect(p.title.toLowerCase(), isNot(contains(v.toLowerCase())), reason: line);
        }
      }
    });
  });

  test('numeric dates and subscriptions with price', () {
    final p = parser.parseText(r'Netflix $15.49/mo renews on the 5th');
    expect(p.title, 'Netflix');
    expect(field(p, 'Price'), r'$15.49/mo');
    expect(p.expiry, DateTime(2026, 10, 5));
    expect(p.category, MemoryCategory.subscription);
  });

  group('prices keep every digit (#80)', () {
    const prices = {
      'Rent ₹2,500': '₹2,500',
      'Laptop ₹12,500': '₹12,500',
      'Loan ₹1,00,000': '₹1,00,000',
      'Bonus ₹12,34,567.50': '₹12,34,567.50',
      r'Laptop $1,250.50': r'$1,250.50',
      'Sofa €1.250,50': '€1.250,50',
      'Lunch €15,49': '€15,49',
      'Lunch ₹500, 20 Jan': '₹500',
      'Deposit ₹15000': '₹15000',
      r'Netflix $15.49/mo': r'$15.49/mo',
      'Netflix ₹1,499 per month': '₹1,499/mo',
      'Rent 2,500 INR': '2,500 INR',
      'Fees 1,20,000 per year': '1,20,000/yr',
    };
    for (final MapEntry(key: text, value: price) in prices.entries) {
      test(text, () => expect(field(parser.parseText(text), 'Price'), price));
    }

    test('in a labelled value, typed or scanned', () {
      expect(field(parser.parseText('Policy no 9812, premium: 12,500'), 'Premium'), '12,500');
      final scan = parser.parseOcr('CAR INSURANCE\nValid until: 14 Mar 2027\nPremium: Rs 12,500\nName: SAMPLE PERSON');
      expect(field(scan, 'Premium'), 'Rs 12,500');
      expect(field(scan, 'Name'), 'SAMPLE PERSON');
    });

    test('a comma outside a number still ends the value', () {
      expect(field(parser.parseText('Paint: Chantilly Lace OC-65, matte'), 'Paint'), 'Chantilly Lace OC-65');
      expect(field(parser.parseText('Sizes: 12, 13'), 'Sizes'), '12');
    });
  });

  group('private numbers are masked (#81)', () {
    // The usual test numbers for cards; none is a real account.
    const cards = {
      'Credit card 4111 1111 1111 1111 expires 08/29': '4111 1111 1111 1111',
      'Card number is 5555555555554444': '5555555555554444',
      'Card: 4111 1111 1111 1111': '4111 1111 1111 1111',
      'Amex 3782 822463 10005': '3782 822463 10005',
      'Visa 4111-1111-1111-1111': '4111-1111-1111-1111',
      '4111 1111 1111 1111': '4111 1111 1111 1111',
      'Library card 1234 5678 9012 3456': '1234 5678 9012 3456',
    };
    for (final MapEntry(key: text, value: number) in cards.entries) {
      test('card: $text', () {
        final p = parser.parseText(text);
        expect(field(p, 'Card #'), number);
        expect(p.isSensitive, isTrue);
        expect(p.title, isNot(matches(r'\d{4}')));
      });
    }

    test('a card keeps its name and expiry', () {
      final p = parser.parseText('Credit card 4111 1111 1111 1111 expires 08/29');
      expect(p.title, 'Credit Card');
      expect(p.expiry, DateTime(2029, 8, 31));
    });

    test('a scanned card is private too', () {
      final p = parser.parseOcr('SAMPLE BANQUE\n4111 1111 1111 1111\nSAMPLE PERSON');
      expect(field(p, 'Card #'), '4111 1111 1111 1111');
      expect(p.isSensitive, isTrue);
    });

    test('other long numbers aren’t taken for cards', () {
      expect(field(parser.parseText('IMEI 490154203237518'), 'IMEI'), '490154203237518');
      expect(field(parser.parseText('Tracking # 512345678901234'), 'Tracking #'), '512345678901234');
      expect(field(parser.parseText('Joe +91 98765 43210'), 'Phone'), '+91 98765 43210');
      for (final text in ['Call 9876543210 9876543211', 'Phone 0091 98765 43210', 'Parcel 4111 1111 1111 1112']) {
        expect(field(parser.parseText(text), 'Card #'), isNull, reason: text);
      }
    });

    test('the last four of a card are not a secret', () {
      expect(parser.parseText('Visa card 4412 renews on the 5th').isSensitive, isFalse);
    });

    test('Aadhaar numbers are labelled as such', () {
      for (final text in [
        'Aadhaar 1234 5678 9012',
        'My Aadhaar card number is 1234 5678 9012',
        'Aadhar: 1234 5678 9012',
        'adhaar no. 123456789012',
      ]) {
        final p = parser.parseText(text);
        expect(field(p, 'Aadhaar #')?.replaceAll(' ', ''), '123456789012', reason: text);
        expect(field(p, 'Phone'), isNull, reason: text);
        expect(p.isSensitive, isTrue, reason: text);
        expect(p.title, isNot(matches(r'\d{4}')), reason: text);
      }
    });

    const codes = {
      'Bike lock, code 4471': ('Bike Lock Code', '4471'),
      'Locker 12 code 0042': ('Locker 12 Code', '0042'),
      'Locker 12, code 0042': ('Locker 12 Code', '0042'),
      'Locker #12 code: 0042': ('Locker #12 Code', '0042'),
      'Building 5 door code 1234#': ('Building 5 Door Code', '1234#'),
      'gym locker code for joe 4412': ('Gym Locker Code For Joe', '4412'),
      'Gate code at the farm is 7788': ('Gate Code At The Farm', '7788'),
      'Code for the bike lock is 4471': ('Code For The Bike Lock', '4471'),
      'Code for locker 12: 0042': ('Code For Locker 12', '0042'),
    };
    for (final MapEntry(key: text, value: (title, code)) in codes.entries) {
      test('lock: $text', () {
        final p = parser.parseText(text);
        expect(p.title, title);
        expect(field(p, 'Code'), code);
        expect(p.isSensitive, isTrue);
        expect(p.category, MemoryCategory.staticFact);
      });
    }

    test('codes that open nothing stay as they were', () {
      for (final text in ['Zip code 560001', 'Promo code 1234', 'Building 5 has 12 floors']) {
        expect(parser.parseText(text).isSensitive, isFalse, reason: text);
      }
    });
  });

  group('parser fixes (#38)', () {
    test('a price with no currency sign goes in the details, not the title', () {
      final p = parser.parseText('Netflix 15.49 per month renews on the 5th');
      expect(p.title, 'Netflix');
      expect(field(p, 'Price'), '15.49/mo');
      expect(p.category, MemoryCategory.subscription);
    });

    test('a locker code is a secret fact, not a subscription', () {
      final p = parser.parseText('Gym locker code 4271');
      expect(p.title, 'Gym Locker Code');
      expect(field(p, 'Code'), '4271');
      expect(p.category, MemoryCategory.staticFact);
      expect(p.recurrence, Recurrence.none);
      expect(p.isSensitive, isTrue);
    });

    test('a code too long to be a lock code is never cut short', () {
      final p = parser.parseText('Gate code: 1234567890123');
      expect(p.fields.where((f) => f.$1 == 'Code'), isEmpty);
      expect(p.fields.map((f) => f.$2), contains('1234567890123'));
    });

    test('a price with thousands keeps every digit', () {
      final p = parser.parseText('Netflix 1,499 per month');
      expect(field(p, 'Price'), '1,499/mo');
      expect(p.title, 'Netflix');
    });

    test('a gym membership that renews is still a subscription', () {
      final p = parser.parseText('Gym membership renews 1 March 2027');
      expect(p.category, MemoryCategory.subscription);
    });

    test('a birthday previews as the occasion its card shows', () {
      final p = parser.parseText('Dad birthday 12 August');
      expect(p.kindLabel, 'Occasion');
      final saved = Memory(
        id: 'b',
        title: p.title,
        rawContent: p.rawText,
        category: p.category,
        createdAt: DateTime(2026),
        updatedAt: DateTime(2026),
      );
      expect(saved.kindLabel, p.kindLabel);
    });
  });

  test('passport with dd/mm/yyyy', () {
    final p = parser.parseText('Passport exp 15/03/2031 no K1234567');
    expect(p.title, 'Passport');
    expect(p.expiry, DateTime(2031, 3, 15));
  });

  group('everyday dates (#83)', () {
    // A Wednesday evening.
    final parser = SmartParser(now: DateTime(2026, 12, 23, 20));
    DateTime? date(String text) => parser.parseText(text).expiry;
    String? time(String text) => field(parser.parseText(text), 'Time');

    test('weekdays', () {
      const friday = '2026-12-25', nextTuesday = '2026-12-29';
      const said = {
        'Dentist next Tuesday at 4pm': nextTuesday,
        'Meeting next week Tuesday': nextTuesday,
        'Meeting Tuesday next week': nextTuesday,
        'Meeting on Friday': friday,
        'Meeting this Friday': friday,
        'Dentist Friday': friday,
        'Dentist Friday 4pm': friday,
        'Assignment due Friday': friday,
        'Pay rent by Friday': friday,
        'Flight to Goa on Fri 10:30': friday,
        'Friday night dinner': friday,
        'Doctor Friday, bring reports': friday,
        'Parcel delivery Friday 2-4pm': friday,
        // Said on a Wednesday.
        'Meeting this Wednesday': '2026-12-23',
        'Meeting on Wednesday': '2026-12-30',
        'Meeting next Wednesday': '2026-12-30',
        'Meeting next Thursday': '2026-12-31',
      };
      said.forEach((text, day) => expect(date(text), DateTime.parse(day), reason: text));
    });

    test('a weekday next to a date is part of it, and the date wins', () {
      const said = {
        'Dentist on Tuesday 5 Jan 2027 at 4pm': '2027-01-05',
        'Dentist Tuesday 5 Jan': '2027-01-05',
        'Dentist Tue, 5 January': '2027-01-05',
        'Dentist on Tuesday the 5th': '2027-01-05',
        'Dentist Tuesday 5th': '2027-01-05',
        'Dentist next Tuesday 5 Jan': '2027-01-05',
        'Dentist Friday, Jan 8': '2027-01-08',
        'Dentist (Fri) 8 Jan': '2027-01-08',
        'Dentist by Friday 08/01/2027': '2027-01-08',
        'Dentist 8 Jan Friday': '2027-01-08',
        'Black Friday 27 Nov 2027': '2027-11-27',
      };
      said.forEach((text, day) {
        final p = parser.parseText(text);
        expect(p.expiry, DateTime.parse(day), reason: text);
        expect(p.title, text.startsWith('Black') ? 'Black Friday' : 'Dentist', reason: text);
      });
    });

    test('a weekly day starts from, and isn’t moved by, another date', () {
      const said = {
        'Yoga every Monday': '2026-12-28',
        'Yoga every Monday 11 Jan': '2027-01-11',
        'Yoga every Monday from 5 Jan': '2027-01-11', // a Tuesday
        'Yoga every Monday starting on the 4th': '2027-01-04',
        'Yoga every Monday until 5 Mar': '2026-12-28',
        'Yoga every Monday since 5 Oct': '2026-10-05',
      };
      said.forEach((text, day) {
        final p = parser.parseText(text);
        expect((p.title, p.recurrence), ('Yoga', Recurrence.weekly), reason: text);
        expect(p.category, MemoryCategory.other, reason: '$text: not a document that renews');
        expect(p.expiry, DateTime.parse(day), reason: text);
      });
    });

    test('names of days that aren’t dates', () {
      for (final text in [
        'Black Friday sale list',
        'Sunday Times subscription',
        'Sun cream SPF 50',
        'monday.com login is sam',
        'Book club last Thursday',
        'Gym open Monday to Friday 9am to 5pm',
        'Office Mon-Fri 10:30-18:00',
        'Meeting room on the 5th floor',
        'Shop at 12 5th street',
      ]) {
        expect(date(text), isNull, reason: text);
      }
    });

    test('a weekday is still a password', () {
      for (final text in ['wifi password is friday', 'Password: friday', 'wifi password friday']) {
        final p = parser.parseText(text);
        expect(field(p, 'Password'), 'friday', reason: text);
        expect(p.expiry, isNull, reason: text);
        expect(p.title.toLowerCase(), isNot(contains('friday')), reason: text);
      }
    });

    test('and a day to change a password is a date', () {
      for (final text in ['Change wifi password by Friday', 'Reset bank PIN on Friday']) {
        final p = parser.parseText(text);
        expect(p.expiry, DateTime(2026, 12, 25), reason: text);
        expect(p.fields, isEmpty, reason: text);
      }
    });

    test('a day of the month on its own', () {
      expect(date('Netflix renews 31st'), DateTime(2026, 12, 31));
      expect(date('Netflix renews 5th'), DateTime(2027, 1, 5));
      expect(date('Rent due 5th'), DateTime(2027, 1, 5));
      expect(parser.parseText('Netflix renews 5th').title, 'Netflix');
      expect(parser.parseText('Netflix renews 5th').recurrence, Recurrence.monthly);
    });

    test('a day the month doesn’t have is its last one', () {
      final p = parser.parseText('Gym membership ends 31 Feb 2027');
      expect(p.expiry, DateTime(2027, 2, 28));
      expect(p.title, 'Gym Membership');
      expect(date('Exam on 31 Nov'), DateTime(2027, 11, 30));
      expect(date('Joe birthday 29 Feb'), DateTime(2027, 2, 28));
      expect(date('Policy expires 45 Mar 2027'), isNot(DateTime(2027, 4, 14)));
    });

    test('"since" looks back, and is only a date for something that repeats', () {
      final owed = parser.parseText('Sam owes me ₹2,500 since 1 Dec');
      expect(owed.expiry, isNull);
      expect(owed.title, 'Sam Owes Me');
      expect(field(owed, 'Price'), '₹2,500');
      final netflix = parser.parseText('Netflix monthly since 5 Jan');
      expect(netflix.expiry, DateTime(2026, 1, 5));
      expect(netflix.recurrence, Recurrence.monthly);
    });

    test('a weekday looks back too after "since" and "expired"', () {
      expect(date('Netflix monthly since Friday'), DateTime(2026, 12, 18));
      expect(date('Loan since Friday'), isNull);
      expect(date('Passport expired on Friday'), DateTime(2026, 12, 18));
      expect(date('Passport expired Wednesday'), DateTime(2026, 12, 16)); // said on a Wednesday
    });

    test('"expired" is a word for the date, and looks back', () {
      final p = parser.parseText('Passport expired 5 Nov');
      expect(p.title, 'Passport');
      expect(p.expiry, DateTime(2026, 11, 5));
      expect(parser.parseText('Passport expired').title, 'Passport');
    });

    test('repeats', () {
      const said = {
        'Trash day every Thursday': (Recurrence.weekly, 'Trash Day', '2026-12-24'),
        'Every Thursday take out the bins': (Recurrence.weekly, 'Take Out The Bins', '2026-12-24'),
        'Gym class every Monday 6pm': (Recurrence.weekly, 'Gym Class', '2026-12-28'),
        'Gym every Mon 6pm': (Recurrence.weekly, 'Gym', '2026-12-28'),
        'Car service every 6 months from 10 Jan': (Recurrence.halfYearly, 'Car Service', '2027-01-10'),
        'Dentist twice a year from 3 Mar': (Recurrence.halfYearly, 'Dentist', '2027-03-03'),
        'Water filter every three months from 1 Feb': (Recurrence.quarterly, 'Water Filter', '2027-02-01'),
        'Rent ₹20,000 every month on the 5th': (Recurrence.monthly, 'Rent', '2027-01-05'),
        'Rent on the 5th': (Recurrence.monthly, 'Rent', '2027-01-05'),
        // No repeat for these, so the words stay where they can be read.
        'Haircut every 2 weeks from 2 Jan': (Recurrence.none, 'Haircut Every 2 Weeks', '2027-01-02'),
        'Netflix every 2 weeks 5 Jan': (Recurrence.none, 'Netflix Every 2 Weeks', '2027-01-05'),
        // Once, not every month.
        'Dentist on the 5th': (Recurrence.none, 'Dentist', '2027-01-05'),
        'Passport renewal 5 Jan': (Recurrence.none, 'Passport', '2027-01-05'),
        'Car insurance renews 4 Feb': (Recurrence.none, 'Car Insurance', '2027-02-04'),
        'Passport renewal appointment 5 Jan': (Recurrence.none, 'Passport Renewal Appointment', '2027-01-05'),
      };
      said.forEach((text, want) {
        final p = parser.parseText(text);
        expect((p.recurrence, p.title, p.expiry), (want.$1, want.$2, DateTime.parse(want.$3)), reason: text);
      });
      final noDate = parser.parseText('Change filter every 6 months');
      expect((noDate.title, noDate.expiry), ('Change Filter Every 6 Months', null));
    });

    test('a subscription with a cadence there’s no repeat for isn’t monthly', () {
      for (final often in ['every day', 'every weekday', 'every 2 weeks', 'every other week', 'fortnightly']) {
        final p = parser.parseText('Netflix $often from 5 Jan');
        expect((p.expiry, p.recurrence), (DateTime(2027, 1, 5), Recurrence.none), reason: often);
        expect(p.title.toLowerCase(), 'netflix $often', reason: 'still there to read');
      }
      expect(parser.parseText('Daily Mail subscription 5 Jan').recurrence, Recurrence.monthly);
    });

    test('a class or a weekly habit isn’t a subscription', () {
      expect(parser.parseText('Gym class every Monday 6pm').category, MemoryCategory.other);
      expect(parser.parseText('Gym every Mon 6pm').category, MemoryCategory.other);
      expect(parser.parseText('Gym membership renews 1 March 2027').category, MemoryCategory.subscription);
    });

    test('times', () {
      const said = {
        'Dentist next Tuesday at 4pm': '4 PM',
        'Meeting at 5 p.m. tomorrow': '5 PM',
        'Pickup 4.30pm tomorrow': '4:30 PM',
        'Meeting at 10:30': '10:30',
        'Train 12 Jan 06:15': '06:15',
        'Interview 5 Jan 4-5pm': '4 PM to 5 PM',
        'Conference 12 Mar 2027 9am-5pm': '9 AM to 5 PM',
        'Every Monday yoga 6:30 am': '6:30 AM',
      };
      said.forEach((text, clock) => expect(time(text), clock, reason: text));
      expect(parser.parseText('Meeting at 10:30').title, 'Meeting');
      expect(parser.parseText('Every Monday yoga 6:30 am').title, 'Yoga');
    });

    test('numbers that aren’t times', () {
      for (final text in [
        'Bible verse John 3:16',
        'Score 10:30',
        'Meeting at 25:70',
        r'Lunch $4.30',
        'Shoe size 7.5',
      ]) {
        expect(time(text), isNull, reason: text);
      }
      final hours = parser.parseText('Office hours: 10:30 to 17:00');
      expect(field(hours, 'Office Hours'), '10:30 to 17:00');
      final meds = parser.parseText('Meds: 1 at 10:30, 5 Jan');
      expect(field(meds, 'Meds'), '1 at 10:30');
    });

    test('titles keep small letters after a number or an accent', () {
      expect(parser.parseText('Shop at 12 5th street').title, 'Shop At 12 5th Street');
      expect(parser.parseText('Naïve art class 5 Jan').title, 'Naïve Art Class');
    });
  });

  test('relative dates', () {
    expect(parser.parseText('Milk expires in 3 days').expiry, DateTime(2026, 9, 26));
    expect(parser.parseText('Renew lease in 2 months').expiry, DateTime(2026, 11, 23));
  });

  test('ocr passport picks future date and doc title', () {
    const ocr =
        'REPUBLIC OF INDIA\nPASSPORT\nPassport No: K1234567\n'
        'Date of Birth 12/05/1998\nDate of Issue 01/02/2021\nDate of Expiry 31/01/2031';
    final p = parser.parseOcr(ocr);
    expect(p.title, 'Passport');
    expect(p.expiry, DateTime(2031, 1, 31));
    expect(p.category, MemoryCategory.expiryDoc);
    expect(p.fields.any((f) => f.$2 == 'K1234567'), isTrue);
  });

  test('card-style MM/YY expiry', () {
    final p = parser.parseText('Visa card Exp: 10/28');
    expect(p.expiry, DateTime(2028, 10, 31));
  });

  test('relationship words become people', () {
    expect(parser.parseText("Mom's shoe size 7.5 US").people, ['Mom']);
    expect(parser.parseText('dad waist 34 in').people, ['Dad']);
  });

  test('possessive names and occasions become people', () {
    expect(parser.parseText("Priya's ring size 6").people, ['Priya']);
    final bday = parser.parseText('Joe Birthday 24th Sept');
    expect(bday.people, ['Joe']);
    expect(bday.expiry, DateTime(2026, 9, 24));
    expect(parser.parseText('Netflix renews on the 5th').people, isEmpty);
  });

  test('known people are matched anywhere', () {
    final p = SmartParser(now: DateTime(2026, 9, 23), knownPeople: ['Joe']);
    expect(p.parseText('gym locker code for joe 4412').people, ['Joe']);
  });

  test('hashtags become tags and leave the title', () {
    final p = parser.parseText('Car insurance expires Nov 12 #car #Renewals, Policy #9812');
    expect(p.tags, ['car', 'renewals']);
    expect(p.title, 'Car Insurance');
    expect(p.fields.where((f) => f.$1 == 'Policy #').single.$2, '9812');
    expect(parser.parseText('Wall paint #F4EFE6').tags, isEmpty);
  });

  test('a document that runs out is a document, whatever it costs a month', () {
    final lease = parser.parseOcr('Residential Lease\nExpiry date: 14 March 2027\nMonthly rent: 1,250');
    expect((lease.category, lease.recurrence), (MemoryCategory.expiryDoc, Recurrence.none));
    expect(lease.expiry, DateTime(2027, 3, 14));
    final policy = parser.parseOcr('CAR INSURANCE POLICY\nValid until: 09 February 2027\nAnnual premium: 12,499');
    expect((policy.category, policy.recurrence), (MemoryCategory.expiryDoc, Recurrence.none));
    final bill = parser.parseOcr('Netflix membership\nBilled monthly\nRenews on 5 January 2027');
    expect((bill.category, bill.recurrence), (MemoryCategory.subscription, Recurrence.monthly));
  });

  test('words about something else running out don’t make a renewal a one-off', () {
    for (final text in [
      'Monthly subscription contract\nRenews on 5 January 2027\nUnused credits expire after cancellation',
      'Monthly membership contract\nExpires if unpaid. Renews on 5 January 2027',
    ]) {
      final p = parser.parseOcr(text);
      expect(p.expiry, DateTime(2027, 1, 5));
      expect((p.category, p.recurrence), (MemoryCategory.subscription, Recurrence.monthly), reason: text);
    }
    final lease = parser.parseOcr('Residential Lease\nMonthly rent: 1,250\nEnd date: 14 March 2027');
    expect((lease.expiry, lease.recurrence), (DateTime(2027, 3, 14), Recurrence.none));
  });

  test('an amount keeps its commas, and other commas still end a value', () {
    String? value(String text) => parser.parseOcr(text).fields.firstOrNull?.$2;
    expect(value('Lease\nMonthly rent: 1,250'), '1,250');
    expect(value('Policy\nPremium: 12,499.50, paid yearly'), '12,499.50');
    expect(value('Policy\nSum insured: ₹5,00,000'), '₹5,00,000');
    expect(value('Sizes: 8, 9, 10'), '8');
    expect(value('Seats: 12,14'), '12');
  });

  test('search terms strip filler', () {
    expect(MemoryRepository.searchTerms("What's Mom's shoe size?"), ['mom', 'shoe', 'size']);
    expect(MemoryRepository.searchTerms('Passport expiry'), ['passport', 'exp']);
  });
}
