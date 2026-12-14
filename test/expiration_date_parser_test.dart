import 'package:flutter_test/flutter_test.dart';
import 'package:fresho_app/expiration_date_parser.dart';

void main() {
  test('extracts French, ISO, and month-year expiration dates', () {
    expect(
      extractExpirationDateCandidates(
        'EXP 05/11/2027; 2028-02-14; à consommer avant 03/2029; 30/06/29',
      ),
      [
        DateTime(2027, 11, 5),
        DateTime(2028, 2, 14),
        DateTime(2029, 3, 31),
        DateTime(2029, 6, 30),
      ],
    );
  });

  test('ignores impossible dates and deduplicates repeated dates', () {
    expect(
      extractExpirationDateCandidates(
        '31/02/2027, 12/04/2028, 12/04/2028, 13/2028, 03/2101, 12/04',
      ),
      [DateTime(2028, 4, 12)],
    );
  });

  test('extracts dates followed by printed batch-code letters', () {
    expect(
      extractExpirationDateCandidates('À consommer avant le : 07.03.2027F'),
      [DateTime(2027, 3, 7)],
    );
  });
}
