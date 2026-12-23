import 'package:lightnovel_epub_hub/engines/protocol.dart';
import 'package:lightnovel_epub_hub/upstream/adapter.dart';
import 'package:test/test.dart';

/// Worded like the Dio exception upstream's requests fail with.
class _UpstreamFailure implements Exception {
  final int status;
  const _UpstreamFailure(this.status);

  @override
  String toString() =>
      'DioException [bad response]: This exception was thrown because the '
      'response has a status code of $status and RequestOptions.validateStatus '
      'was configured to throw for this status code.';
}

void main() {
  test('a rate limit of upstream\'s own requests gets the protocol code', () {
    expect(upstreamErrorCode(const _UpstreamFailure(429)), rateLimitedCode);
    expect(upstreamErrorCode(const _UpstreamFailure(503)), isNull);
    // Only the status counts, not the digits elsewhere in a message.
    expect(upstreamErrorCode(StateError('HTTP 500: /novel/1429.html')), isNull);
    expect(upstreamErrorCode(StateError('找不到分卷：第429卷')), isNull);
  });

  test('a typed failure keeps its own code', () {
    expect(
      upstreamErrorCode(const EngineException('x', code: rateLimitedCode)),
      rateLimitedCode,
    );
    expect(upstreamErrorCode(const EngineException('x')), isNull);
  });
}
