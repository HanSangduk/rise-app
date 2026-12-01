import 'dart:math';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rise_member/core/network/idempotency_keys.dart';

import 'scripted_adapter.dart';

void main() {
  late DateTime clock;
  late IdempotencyKeyRegistry reg;
  setUp(() {
    clock = DateTime(2026, 12, 1);
    reg = IdempotencyKeyRegistry(now: () => clock, random: Random(1));
  });

  test('키는 소문자 hex 32자이고 매번 다르다', () {
    final a = reg.newKey();
    expect(a, matches(RegExp(r'^[0-9a-f]{32}$')));
    expect(reg.newKey(), isNot(a));
  });

  test('기억이 없으면 호출마다 새 키', () {
    expect(reg.keyFor('fp'), isNot(reg.keyFor('fp')));
  });

  test('일시적 실패 뒤 10분 안이면 같은 키를 재사용', () {
    final k = reg.keyFor('fp');
    reg.rememberTransient('fp', k);
    clock = clock.add(const Duration(minutes: 9, seconds: 59));
    expect(reg.keyFor('fp'), k);
    expect(reg.keyFor('other'), isNot(k));
  });

  test('10분이 지나면 만료 — 새 키', () {
    final k = reg.keyFor('fp');
    reg.rememberTransient('fp', k);
    clock = clock.add(const Duration(minutes: 10));
    expect(reg.keyFor('fp'), isNot(k));
    expect(reg.rememberedCount, 0);
  });

  test('성공·확정 실패는 forget — 새 키', () {
    final k = reg.keyFor('fp');
    reg.rememberTransient('fp', k);
    reg.forget('fp');
    expect(reg.keyFor('fp'), isNot(k));
  });

  group('fingerprint', () {
    test('메서드·경로·쿼리·바디가 같으면 같고 다르면 다르다', () {
      String? fp(String m, String p, {Object? data, Map<String, dynamic>? q}) =>
          IdempotencyKeyRegistry.fingerprint(
            RequestOptions(
              method: m,
              path: p,
              data: data,
              queryParameters: q ?? {},
            ),
          );
      expect(
        fp('POST', '/a', data: {'x': 1}),
        fp('POST', '/a', data: {'x': 1}),
      );
      expect(
        fp('POST', '/a', data: {'x': 1}),
        isNot(fp('POST', '/a', data: {'x': 2})),
      );
      expect(fp('POST', '/a'), isNot(fp('PUT', '/a')));
      expect(fp('POST', '/a', q: {'d': '1'}), isNot(fp('POST', '/a')));
    });

    test('FormData는 null — 매번 새 키', () {
      expect(
        IdempotencyKeyRegistry.fingerprint(
          RequestOptions(method: 'POST', path: '/a', data: FormData()),
        ),
        isNull,
      );
    });
  });

  group('IdempotencyInterceptor', () {
    late ScriptedAdapter adapter;
    late Dio dio;
    void build(List<Object> script) {
      adapter = ScriptedAdapter(script);
      dio = Dio(BaseOptions(baseUrl: 'http://t'))..httpClientAdapter = adapter;
      dio.interceptors.add(IdempotencyInterceptor(reg));
    }

    String? keyOf(int i) =>
        adapter.calls[i].headers['Idempotency-Key'] as String?;

    test('GET에는 붙이지 않고, 직접 준 키는 존중한다', () async {
      build([200]);
      await dio.get<dynamic>('/x');
      expect(keyOf(0), isNull);
      await dio.post<dynamic>(
        '/x',
        options: Options(headers: {'Idempotency-Key': 'mine'}),
      );
      expect(keyOf(1), 'mine');
    });

    test('일시적 실패 뒤 같은 동작을 다시 누르면 같은 키 — 성공하면 다음엔 새 키', () async {
      build([503, 200, 200]);
      await expectLater(
        dio.post<dynamic>('/x', data: {'a': 1}),
        throwsA(isA<DioException>()),
      );
      await dio.post<dynamic>('/x', data: {'a': 1});
      expect(keyOf(1), keyOf(0));
      await dio.post<dynamic>('/x', data: {'a': 1});
      expect(keyOf(2), isNot(keyOf(0)));
    });

    test('A→B→A — 사이의 변경 요청이 성공하면 같은 동작도 새 키', () async {
      build([503, 200, 200]); // POST A(전송 응답 유실) → DELETE B 성공 → POST A
      await expectLater(
        dio.post<dynamic>('/book', data: {'slot': 1}),
        throwsA(isA<DioException>()),
      );
      await dio.delete<dynamic>('/book/1');
      await dio.post<dynamic>('/book', data: {'slot': 1});
      expect(keyOf(2), isNot(keyOf(0)));
    });

    test('GET 성공은 기억을 지우지 않는다', () async {
      build([503, 200, 200]);
      await expectLater(
        dio.post<dynamic>('/book', data: {'slot': 1}),
        throwsA(isA<DioException>()),
      );
      await dio.get<dynamic>('/list');
      await dio.post<dynamic>('/book', data: {'slot': 1});
      expect(keyOf(2), keyOf(0));
    });

    test('바디가 다르면 다른 키', () async {
      build([503, 200]);
      await expectLater(
        dio.post<dynamic>('/x', data: {'a': 1}),
        throwsA(isA<DioException>()),
      );
      await dio.post<dynamic>('/x', data: {'a': 2});
      expect(keyOf(1), isNot(keyOf(0)));
    });

    test('4xx(확정 실패)는 잊는다', () async {
      build([503, 400, 200]);
      await expectLater(
        dio.put<dynamic>('/x', data: {'a': 1}),
        throwsA(isA<DioException>()),
      );
      await expectLater(
        dio.put<dynamic>('/x', data: {'a': 1}),
        throwsA(isA<DioException>()),
      );
      await dio.put<dynamic>('/x', data: {'a': 1});
      expect(keyOf(1), keyOf(0));
      expect(keyOf(2), isNot(keyOf(1)));
    });
  });
}
