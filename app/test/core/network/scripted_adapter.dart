import 'dart:convert';
import 'dart:io' show SocketException;
import 'dart:typed_data';

import 'package:dio/dio.dart';

/// 스크립트대로 응답하는 가짜 어댑터. 항목: [int] 상태코드, [ScriptedResponse], 또는 던질 예외.
class ScriptedResponse {
  const ScriptedResponse(this.status, {this.body, this.headers = const {}});
  final int status;
  final Object? body;
  final Map<String, String> headers;
}

class ScriptedAdapter implements HttpClientAdapter {
  ScriptedAdapter(this.script);

  final List<Object> script;
  final List<RequestOptions> calls = [];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    calls.add(options);
    final step =
        script[calls.length > script.length
            ? script.length - 1
            : calls.length - 1];
    if (step is DioException) throw step.copyWith(requestOptions: options);
    if (step is SocketException) throw step;
    final r = step is int ? ScriptedResponse(step) : step as ScriptedResponse;
    final text = r.body == null
        ? '{}'
        : (r.body is String ? r.body as String : jsonEncode(r.body));
    return ResponseBody.fromString(
      text,
      r.status,
      headers: {
        Headers.contentTypeHeader: ['application/json'],
        for (final e in r.headers.entries) e.key: [e.value],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

DioException connErr() => DioException(
  requestOptions: RequestOptions(path: '/x'),
  type: DioExceptionType.connectionError,
);

/// Google 프런트엔드/Hosting이 내는 HTML 503 — 컨테이너가 답하지 않았다.
const html503 = ScriptedResponse(
  503,
  body: '<html>503</html>',
  headers: {'content-type': 'text/html'},
);
