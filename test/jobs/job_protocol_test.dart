import 'dart:convert';

import 'package:lightnovel_epub_hub/jobs/job_protocol.dart';
import 'package:test/test.dart';

void main() {
  test('a job spec survives the JSON file handed to the job process', () {
    const spec = JobSpec(
      source: 'wenku8',
      bookId: 12,
      bookTitle: '书',
      volumes: ['第1卷', '第2卷'],
      merge: true,
      traditional: false,
      engineDir: '/app/engines/wenku8',
      workDir: '/data/jobs/3',
    );
    final back = JobSpec.fromJson(
      jsonDecode(jsonEncode(spec.toJson())) as Map<String, Object?>,
    );
    expect(back.toJson(), spec.toJson());
    expect(back.volumes, ['第1卷', '第2卷']);
    expect(back.merge, isTrue);
    expect(back.traditional, isFalse);
  });

  test('the title may be absent', () {
    final spec = JobSpec.fromJson({
      'source': 'bilinovel',
      'bookId': 1,
      'bookTitle': null,
      'volumes': <String>[],
      'merge': false,
      'traditional': true,
      'engineDir': 'e',
      'workDir': 'w',
    });
    expect(spec.bookTitle, isNull);
  });

  test('missing fields are rejected rather than defaulted', () {
    expect(
      () => JobSpec.fromJson({'source': 'bilinovel'}),
      throwsA(isA<TypeError>()),
    );
  });

  test('the event prefix marks a line as an event', () {
    expect(eventPrefix, endsWith(' '));
    expect('$eventPrefix{"a":1}'.startsWith(eventPrefix), isTrue);
  });
}
