import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mornye/services/ai_sign_in.dart';
import 'package:mornye/services/lyrics_ai_client.dart';

const _plan =
    'openid profile email offline_access resource.invoke '
    'chatgpt.tokens.use.direct';

String _idToken(Map<String, Object?> claims) =>
    'h.${base64Url.encode(utf8.encode(jsonEncode(claims))).replaceAll('=', '')}.s';

/// Answers a sign-in page as the browser does when the user agrees.
Future<bool> _agree(Uri page, Map<String, String> answer) async {
  final target =
      page.queryParameters['redirect_uri'] ??
      page.queryParameters['callback_url']!;
  final client = HttpClient();
  Future<int> visit(Map<String, String> query) async {
    final request = await client.getUrl(
      Uri.parse(target).replace(queryParameters: query),
    );
    return (await request.close()).statusCode;
  }

  // Another app on the phone cannot answer in the browser's place.
  expect(await visit({...answer, 'state': 'guess'}), HttpStatus.notFound);
  unawaited(
    visit({
      ...answer,
      'state': page.queryParameters['state']!,
    }).whenComplete(client.close),
  );
  return true;
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  // The sign-in page answers on a real local port.
  HttpOverrides.global = null;

  late Map<String, Object?> saved;
  late DateTime now;
  final requests = <http.Request>[];
  late http.Response Function(http.Request request) reply;

  ChatGptAccount account() => ChatGptAccount(
    client: MockClient((request) async {
      requests.add(request);
      return reply(request);
    }),
    read: () async => saved.isEmpty ? null : jsonEncode(saved),
    write: (value) async =>
        saved = (jsonDecode(value) as Map).cast<String, Object?>(),
    now: () => now,
  );

  setUp(() {
    saved = {};
    requests.clear();
    now = DateTime(2026, 12, 24);
  });

  http.Response tokens(String nonce, {String scope = _plan, int n = 1}) =>
      http.Response(
        jsonEncode({
          'access_token': 'access$n',
          'refresh_token': 'refresh$n',
          'id_token': _idToken({'nonce': nonce, 'email': 'me@example.com'}),
          'expires_in': 3600,
          'scope': scope,
        }),
        200,
      );

  group('ChatGPT', () {
    test('signs in, registers the app and renews its token', () async {
      late Uri page;
      reply = (_) => tokens(page.queryParameters['nonce']!);
      final chatGpt = account();
      expect(await chatGpt.label(), isEmpty);
      await chatGpt.signIn(
        open: (uri) {
          page = uri;
          return _agree(uri, {'code': 'c0de', 'client_id': 'oaiapp_1'});
        },
      );

      final asked = page.queryParameters;
      expect(page.host, 'auth.openai.com');
      expect(asked['client_id'], 'dynamic_agent_client');
      expect(asked['agent_name_hint'], 'Mornye');
      expect(asked['ext_agent_host_id'], startsWith('urn:uuid:'));
      expect(asked['redirect_uri'], startsWith('http://127.0.0.1:'));
      expect(asked['redirect_uri'], endsWith('/auth/callback'));
      expect(asked['scope'], _plan);
      expect(asked['code_challenge_method'], 'S256');
      final exchange = requests.single.bodyFields;
      expect(exchange['client_id'], 'oaiapp_1');
      expect(exchange['code'], 'c0de');
      expect(exchange['redirect_uri'], asked['redirect_uri']);
      expect(await chatGpt.label(), 'me@example.com');
      expect(await chatGpt.accessToken(), 'access1');
      expect(requests, hasLength(1));

      // An hour later, two requests at once renew it a single time.
      now = now.add(const Duration(hours: 1));
      reply = (_) => tokens('', n: 2);
      expect(
        await Future.wait([chatGpt.accessToken(), chatGpt.accessToken()]),
        ['access2', 'access2'],
      );
      expect(requests, hasLength(2));
      expect(requests.last.bodyFields['grant_type'], 'refresh_token');
      expect(requests.last.bodyFields['refresh_token'], 'refresh1');
      expect(saved['refresh_token'], 'refresh2');
    });

    test('a sign-in without the plan saves nothing', () async {
      late Uri page;
      reply = (_) =>
          tokens(page.queryParameters['nonce']!, scope: 'openid email');
      await expectLater(
        account().signIn(
          open: (uri) {
            page = uri;
            return _agree(uri, {'code': 'c', 'client_id': 'oaiapp_1'});
          },
        ),
        throwsA(
          isA<AiSignInException>().having(
            (e) => e.problem,
            'problem',
            AiSignInProblem.planNotShared,
          ),
        ),
      );
      expect(saved, isEmpty);
    });

    test('an ended session asks for a new sign-in and keeps the app', () async {
      saved = {
        'device_id': 'urn:uuid:1',
        'client_id': 'oaiapp_1',
        'access_token': 'old',
        'refresh_token': 'used',
        'expires_at': 0,
      };
      reply = (_) => http.Response('{"error":"refresh_token_expired"}', 400);
      final chatGpt = account();
      await expectLater(
        chatGpt.accessToken(),
        throwsA(
          isA<LyricsAiException>().having(
            (e) => e.kind,
            'kind',
            LyricsAiErrorKind.signedOut,
          ),
        ),
      );
      expect(await chatGpt.label(), isEmpty);
      expect(saved['client_id'], 'oaiapp_1');
      expect(saved.containsKey('refresh_token'), isFalse);
    });

    test('a closed page gives up without an answer', () async {
      final closed = Completer<void>();
      reply = (_) => http.Response('', 500);
      final signIn = account().signIn(
        open: (_) async => true,
        cancelled: closed.future,
      );
      closed.complete();
      await expectLater(signIn, throwsA(isA<AiSignInException>()));
      expect(requests, isEmpty);
    });
  });

  test('OpenRouter hands over a key made for the app', () async {
    late Uri page;
    late Map<String, Object?> sent;
    final key = await signInToOpenRouter(
      client: MockClient((request) async {
        sent = (jsonDecode(request.body) as Map).cast<String, Object?>();
        return http.Response('{"key":"sk-or-v1-test"}', 200);
      }),
      open: (uri) {
        page = uri;
        return _agree(uri, {'code': 'abc'});
      },
    );
    expect(key, 'sk-or-v1-test');
    expect(page.host, 'openrouter.ai');
    expect(
      page.queryParameters['callback_url'],
      startsWith('http://localhost:'),
    );
    expect(sent['code'], 'abc');
    expect(sent['code_verifier'], isNotEmpty);
  });

  // Android 15 and newer cut the internet of an app that a browser covers.
  group('a browser that covers the app', () {
    late bool online;
    late int sent;
    http.Response send(http.Response Function() answer) {
      sent++;
      if (!online) throw http.ClientException('Failed host lookup');
      return answer();
    }

    /// What Android's side sends; Flutter adds the states in between.
    Future<void> become(AppLifecycleState state) =>
        binding.defaultBinaryMessenger.handlePlatformMessage(
          SystemChannels.lifecycle.name,
          SystemChannels.lifecycle.codec.encodeMessage('$state'),
          (_) {},
        );

    setUp(() {
      online = false;
      sent = 0;
    });
    tearDown(() => become(AppLifecycleState.resumed));

    Future<bool> cover(
      Uri page,
      Map<String, String> answer, [
      AppLifecycleState state = AppLifecycleState.paused,
    ]) async {
      await become(state);
      return _agree(page, answer);
    }

    /// Comes back to the app, whose network follows a moment later.
    Future<void> comeBack() async {
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(sent, 0, reason: 'nothing can leave while the app is covered');
      await become(AppLifecycleState.resumed);
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(sent, 1);
      online = true;
    }

    test('does not break signing in to ChatGPT', () async {
      late Uri page;
      reply = (_) => send(() => tokens(page.queryParameters['nonce']!));
      final chatGpt = account();
      final signIn = chatGpt.signIn(
        open: (uri) {
          page = uri;
          return cover(uri, {'code': 'c0de', 'client_id': 'oaiapp_1'});
        },
      );
      await Future.wait([signIn, comeBack()]);
      expect(sent, 2);
      expect(await chatGpt.label(), 'me@example.com');
    });

    // Android may also close the app's screen behind the browser.
    for (final state in [
      AppLifecycleState.paused,
      AppLifecycleState.detached,
    ]) {
      test('does not break signing in to OpenRouter (${state.name})', () async {
        final key = signInToOpenRouter(
          client: MockClient(
            (_) async =>
                send(() => http.Response('{"key":"sk-or-v1-test"}', 200)),
          ),
          open: (uri) => cover(uri, {'code': 'abc'}, state),
        );
        await Future.wait([key, comeBack()]);
        expect(sent, 2);
        expect(await key, 'sk-or-v1-test');
      });
    }

    test('says so when the network stays away', () async {
      reply = (_) => send(() => http.Response('', 500));
      await expectLater(
        account().signIn(
          open: (uri) => _agree(uri, {'code': 'c', 'client_id': 'oaiapp_1'}),
        ),
        throwsA(
          isA<LyricsAiException>().having(
            (e) => e.kind,
            'kind',
            LyricsAiErrorKind.network,
          ),
        ),
      );
      expect(sent, 4);
      expect(saved, isEmpty);
    });
  });

  group('lyrics with a ChatGPT plan', () {
    const config = LyricsAiConfig(
      provider: LyricsAiProvider.chatGpt,
      model: 'gpt-test',
      apiKey: 'me@example.com',
    );
    String events(List<Map<String, Object?>> events) => events
        .map((e) => 'event: ${e['type']}\ndata: ${jsonEncode(e)}\n')
        .join('\n');

    test('sends what a plan accepts and reads the stream', () async {
      late http.Request sent;
      final client = LyricsAiClient(
        config,
        chatGptToken: () async => 'token',
        client: MockClient((request) async {
          sent = request;
          return http.Response(
            events([
              {
                'type': 'response.output_text.delta',
                'delta': '{"lines":[{"id":1,',
              },
              {
                'type': 'response.output_text.delta',
                'delta': '"text":"Hola"}]}',
              },
              {'type': 'response.completed'},
            ]),
            200,
          );
        }),
      );
      final lines = await client.translate([
        const LyricsAiItem(1, 'Hello'),
      ], systemPrompt: 'Translate');
      expect(lines[1]?.text, 'Hola');
      expect(sent.url.toString(), 'https://api.openai.com/v1/responses');
      expect(sent.headers['Authorization'], 'Bearer token');
      final body = jsonDecode(sent.body) as Map;
      expect(body['store'], isFalse);
      expect(body['stream'], isTrue);
      expect(body.keys, isNot(contains('temperature')));
      expect(body.keys, isNot(contains('max_output_tokens')));
      // The account's name never leaves the phone as a key.
      expect(sent.headers.values.join(), isNot(contains('me@example.com')));
    });

    test('lists the models the plan offers, in its order', () {
      expect(
        parseLyricsModelList(
          LyricsAiProvider.chatGpt,
          '{"models":[{"slug":"b","visibility":"list"},'
          '{"slug":"hidden","visibility":"hide"},'
          '{"slug":"a","visibility":"list"}]}',
        ),
        ['b', 'a'],
      );
    });

    test('explains what went wrong', () {
      LyricsAiErrorKind kind(int status, String code) =>
          lyricsAiErrorForResponse(
            LyricsAiProvider.chatGpt,
            status,
            '{"error":{"code":"$code"}}',
          ).kind;
      expect(
        kind(429, 'subscription_sharing_usage_limit_exceeded'),
        LyricsAiErrorKind.quota,
      );
      expect(
        kind(403, 'subscription_sharing_user_not_eligible'),
        LyricsAiErrorKind.planRequired,
      );
      expect(kind(401, ''), LyricsAiErrorKind.signedOut);
      expect(
        () => extractChatGptText(
          events([
            {'type': 'response.output_text.delta', 'delta': 'half'},
          ]),
        ),
        throwsA(isA<LyricsAiException>()),
      );
    });
  });
}
