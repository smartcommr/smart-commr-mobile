import 'package:flutter_test/flutter_test.dart';
import 'package:smart_commr/core/utils/validators.dart';

void main() {
  group('required', () {
    test('rejects null, empty, whitespace', () {
      expect(Validators.required(null), ValidationError.required);
      expect(Validators.required(''), ValidationError.required);
      expect(Validators.required('   '), ValidationError.required);
    });
    test('accepts any content', () {
      expect(Validators.required('0'), isNull);
    });
  });

  group('ngPhone', () {
    test('accepts valid NG mobile numbers across networks', () {
      for (final n in [
        '08031234567', // MTN
        '07051234567', // Glo
        '08181234567', // 9mobile
        '09091234567', // Airtel
        '09151234567', // new 091x range
      ]) {
        expect(Validators.ngPhone(n), isNull, reason: n);
      }
    });
    test('tolerates spaces and dashes', () {
      expect(Validators.ngPhone('0803 123 4567'), isNull);
      expect(Validators.ngPhone('0803-123-4567'), isNull);
    });
    test('rejects wrong length, prefix, non-digits', () {
      expect(Validators.ngPhone('0803123456'), ValidationError.phone); // 10
      expect(Validators.ngPhone('080312345678'), ValidationError.phone); // 12
      expect(Validators.ngPhone('1803123456七'), ValidationError.phone);
      expect(Validators.ngPhone('06031234567'), ValidationError.phone);
      expect(Validators.ngPhone('+2348031234567'), ValidationError.phone);
    });
    test('passes on empty (compose with required when mandatory)', () {
      expect(Validators.ngPhone(''), isNull);
      expect(Validators.ngPhone(null), isNull);
    });
  });

  group('nonNegativeInt', () {
    test('accepts 0 and positive integers', () {
      expect(Validators.nonNegativeInt('0'), isNull);
      expect(Validators.nonNegativeInt('42'), isNull);
    });
    test('rejects negatives, decimals, text', () {
      expect(Validators.nonNegativeInt('-1'), ValidationError.negative);
      expect(Validators.nonNegativeInt('3.5'), ValidationError.integer);
      expect(Validators.nonNegativeInt('abc'), ValidationError.integer);
    });
  });

  group('email', () {
    test('accepts ordinary addresses', () {
      expect(Validators.email('worker@example.org'), isNull);
      expect(Validators.email('a.b+tag@sub.domain.ng'), isNull);
    });
    test('rejects malformed addresses', () {
      expect(Validators.email('not-an-email'), ValidationError.email);
      expect(Validators.email('a@b'), ValidationError.email);
      expect(Validators.email('a@.com'), ValidationError.email);
      expect(Validators.email('@x.com'), ValidationError.email);
    });
  });

  group('compose', () {
    final v = Validators.compose([Validators.required, Validators.ngPhone]);
    test('first failure wins', () {
      expect(v(''), ValidationError.required);
      expect(v('123'), ValidationError.phone);
      expect(v('08031234567'), isNull);
    });
  });
}
