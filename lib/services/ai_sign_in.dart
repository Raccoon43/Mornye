import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:mornye/services/lyrics_ai_client.dart';
import 'package:mornye/services/secure_storage_options.dart';
import 'package:mornye/utils/desktop_platform.dart';
import 'package:mornye/utils/logger.dart';
import 'package:url_launcher/url_launcher.dart';

final _log = AppLogger('AiSignIn');

/// Why a browser sign-in ended without one.
enum AiSignInProblem {
  /// No browser opened.
  browser,

  /// The user closed the page, refused or took too long.
  cancelled,

  /// Signed in to ChatGPT without letting the app use the plan.
  planNotShared,

  /// The service answered with something else.
  failed,
}

class AiSignInException implements Exception {
  const AiSignInException(this.problem);

  final AiSignInProblem problem;

  @override
  String toString() => 'AiSignInException(${problem.name})';
}

String _randomToken([int bytes = 32]) {
  final random = Random.secure();
  return base64Url
      .encode([for (var i = 0; i < bytes; i++) random.nextInt(256)])
      .replaceAll('=', '');
}

String _codeChallenge(String verifier) => base64Url
    .encode(sha256.convert(ascii.encode(verifier)).bytes)
    .replaceAll('=', '');

/// Opens [uri] over the app, else in the browser.
Future<bool> openSignInPage(Uri uri) async {
  for (final mode in [
    if (!isDesktopPlatform) LaunchMode.inAppBrowserView,
    LaunchMode.externalApplication,
  ]) {
    try {
      if (await launchUrl(uri, mode: mode)) return true;
    } on PlatformException {
      // The other way may still work.
    }
  }
  return false;
}

/// Runs one sign-in in the browser and returns what its last page sent back.
///
/// That page is this device's own: only an app on it can answer on
/// [host], and only the answer carrying [state] counts.
Future<Map<String, String>> _browserSignIn({
  required String host,
  required String path,
  required String state,
  required Uri Function(String callback) page,
  required Future<bool> Function(Uri uri) open,
  Future<void>? cancelled,
  int port = 0,
  Duration timeout = const Duration(minutes: 15),
}) async {
  HttpServer server;
  try {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, port);
  } on SocketException {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  }
  final answer = Completer<Map<String, String>>();
  final requests = server.listen((request) async {
    final query = request.uri.queryParameters;
    final ours = request.uri.path == path && query['state'] == state;
    try {
      request.response
        ..statusCode = ours ? HttpStatus.ok : HttpStatus.notFound
        ..headers.contentType = ContentType.html
        ..headers.set(HttpHeaders.cacheControlHeader, 'no-store')
        ..write(ours ? _returnPage : '');
      await request.response.close();
    } on Object {
      // The answer counts even when the browser does not wait for the page.
    }
    if (ours && !answer.isCompleted) answer.complete(query);
  });
  try {
    final callback = 'http://$host:${server.port}$path';
    if (!await open(page(callback))) {
      throw const AiSignInException(AiSignInProblem.browser);
    }
    return await Future.any([
      answer.future,
      if (cancelled != null)
        cancelled.then(
          (_) => throw const AiSignInException(AiSignInProblem.cancelled),
        ),
    ]).timeout(
      timeout,
      onTimeout: () => throw const AiSignInException(AiSignInProblem.cancelled),
    );
  } finally {
    await requests.cancel();
    await server.close();
  }
}

const _returnPage =
    '<!doctype html><meta charset="utf-8">'
    '<meta name="viewport" content="width=device-width,initial-scale=1">'
    '<title>Mornye</title>'
    '<body style="font:18px system-ui;text-align:center;padding:20vh 24px">'
    '<p><b>Done.</b></p><p>Close this page to go back to Mornye.</p>';

/// Sends the request that ends a browser sign-in, once the app is in view.
///
/// Android 15 and newer cut the internet of an app that a browser covers; only
/// this device's own pages stay within reach. The network can take a moment to
/// come back, so a request that could not leave is sent again.
Future<http.Response> _finishSignIn(
  Future<http.Response> Function() send,
) async {
  for (var tries = 1; ; tries++) {
    await _appInView();
    try {
      return await send();
    } on http.ClientException {
      if (tries == 4) rethrow;
    }
    await Future<void>.delayed(const Duration(seconds: 1));
  }
}

Future<void> _appInView() async {
  switch (WidgetsBinding.instance.lifecycleState) {
    case null || AppLifecycleState.resumed || AppLifecycleState.inactive:
      return;
    case _:
      final shown = Completer<void>();
      void done() {
        if (!shown.isCompleted) shown.complete();
      }

      // A screen that Android closed behind the browser skips onShow.
      final listener = AppLifecycleListener(onShow: done, onResume: done);
      await shown.future;
      listener.dispose();
  }
}

/// Signs in to OpenRouter and returns the key it makes for this app, so the
/// user never sees one.
Future<String> signInToOpenRouter({
  http.Client? client,
  Future<bool> Function(Uri uri) open = openSignInPage,
  Future<void>? cancelled,
}) async {
  final verifier = _randomToken();
  final state = _randomToken();
  final answer = await _browserSignIn(
    host: 'localhost',
    path: '/openrouter',
    state: state,
    open: open,
    cancelled: cancelled,
    page: (callback) => Uri.https('openrouter.ai', '/auth', {
      'callback_url': callback,
      'code_challenge': _codeChallenge(verifier),
      'code_challenge_method': 'S256',
      'key_label': 'Mornye',
      'state': state,
    }),
  );
  final code = answer['code'];
  if (code == null) throw const AiSignInException(AiSignInProblem.cancelled);
  final sender = client ?? http.Client();
  final http.Response response;
  try {
    response = await _finishSignIn(
      () => sender
          .post(
            Uri.https('openrouter.ai', '/api/v1/auth/keys'),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({
              'code': code,
              'code_verifier': verifier,
              'code_challenge_method': 'S256',
            }),
          )
          .timeout(const Duration(seconds: 30)),
    );
  } on Exception catch (error) {
    _log.w('OpenRouter sign-in failed: ${error.runtimeType}');
    throw const AiSignInException(AiSignInProblem.failed);
  } finally {
    if (client == null) sender.close();
  }
  final key = _json(response.body)?['key'];
  if (response.statusCode != 200 || key is! String || key.isEmpty) {
    _log.w('OpenRouter sign-in failed: HTTP ${response.statusCode}');
    throw const AiSignInException(AiSignInProblem.failed);
  }
  return key;
}

Map<String, Object?>? _json(String body) {
  try {
    final json = jsonDecode(body);
    return json is Map<String, Object?> ? json : null;
  } on FormatException {
    return null;
  }
}

/// The user's ChatGPT sign-in: AI lyrics then use their Plus or Pro plan.
final chatGptAccount = ChatGptAccount();

/// OpenAI's "Sign in with ChatGPT" for open-source apps. The app registers
/// itself in the first sign-in, so there is no key and no secret to ship.
class ChatGptAccount {
  ChatGptAccount({
    http.Client? client,
    Future<String?> Function()? read,
    Future<void> Function(String value)? write,
    DateTime Function() now = DateTime.now,
  }) : _client = client ?? http.Client(),
       _read = read ?? (() => _storage.read(key: _storageKey)),
       _write =
           write ?? ((value) => _storage.write(key: _storageKey, value: value)),
       _now = now;

  static const _storage = FlutterSecureStorage(
    aOptions: secureStorageAndroidOptions,
    mOptions: secureStorageMacOsOptions,
  );
  static const _storageKey = 'lyrics_ai_chatgpt_account';

  static const _authority = 'auth.openai.com';
  static const _tokenPath = '/api/accounts/oauth/token';
  static const _resource = 'https://api.openai.com/v1';
  static const _planScope = 'chatgpt.tokens.use.direct';
  static const _firstClientId = 'dynamic_agent_client';

  /// Answers to a refresh that only a new sign-in can fix.
  static const _signedOutErrors = [
    'invalid_grant',
    'invalid_refresh_token',
    'token_expired',
    'refresh_token_expired',
    'refresh_token_invalidated',
    'refresh_token_reused',
  ];

  final http.Client _client;
  final Future<String?> Function() _read;
  final Future<void> Function(String value) _write;
  final DateTime Function() _now;

  Map<String, Object?>? _account;
  Future<String>? _refreshing;

  Future<Map<String, Object?>> _load() async {
    final loaded = _account;
    if (loaded != null) return loaded;
    String? saved;
    try {
      saved = await _read();
    } catch (error) {
      _log.w('Could not read the ChatGPT sign-in: ${error.runtimeType}');
    }
    return _account = {...?(saved == null ? null : _json(saved))};
  }

  Future<void> _save(Map<String, Object?> account) async {
    _account = account;
    await _write(jsonEncode(account));
  }

  /// Who is signed in, or an empty string.
  Future<String> label() async {
    final account = await _load();
    if (account['refresh_token'] == null) return '';
    final email = account['email'];
    return email is String && email.isNotEmpty ? email : 'ChatGPT';
  }

  Future<void> signIn({
    Future<bool> Function(Uri uri) open = openSignInPage,
    Future<void>? cancelled,
  }) async {
    final account = await _load();
    final known = account['client_id'] as String?;
    final device = account['device_id'] as String? ?? 'urn:uuid:${_uuid()}';
    final verifier = _randomToken();
    final state = _randomToken();
    final nonce = _randomToken();
    late String callbackUrl;
    final answer = await _browserSignIn(
      host: '127.0.0.1',
      path: '/auth/callback',
      port: 1455,
      state: state,
      open: open,
      cancelled: cancelled,
      page: (callback) {
        callbackUrl = callback;
        return Uri.https(_authority, '/api/accounts/authorize', {
          'client_id': known ?? _firstClientId,
          if (known == null) 'agent_name_hint': 'Mornye',
          'ext_agent_host_id': device,
          'id_token_hint': ?account['id_token'] as String?,
          'response_type': 'code',
          'redirect_uri': callback,
          'scope':
              'openid profile email offline_access resource.invoke $_planScope',
          'resource': _resource,
          'state': state,
          'nonce': nonce,
          'code_challenge_method': 'S256',
          'code_challenge': _codeChallenge(verifier),
        });
      },
    );
    if (answer['error'] case final error?) {
      _log.w('ChatGPT sign-in refused: $error');
      if (error == 'access_denied') {
        throw const AiSignInException(AiSignInProblem.cancelled);
      }
      // A registration OpenAI no longer takes: the next try makes a new one.
      if (known != null) await _save({'device_id': device});
      throw const AiSignInException(AiSignInProblem.failed);
    }
    final clientId = answer['client_id'] ?? known;
    final code = answer['code'];
    if (clientId == null || clientId == _firstClientId || code == null) {
      throw const AiSignInException(AiSignInProblem.failed);
    }
    final (:status, :body) = await _post({
      'grant_type': 'authorization_code',
      'client_id': clientId,
      'code': code,
      'code_verifier': verifier,
      'redirect_uri': callbackUrl,
      'resource': _resource,
    }, endsSignIn: true);
    final claims = _claims(body?['id_token']);
    if (status != 200 ||
        body?['access_token'] is! String ||
        body?['refresh_token'] is! String ||
        claims?['nonce'] != nonce) {
      _log.w('ChatGPT sign-in failed: HTTP $status');
      throw const AiSignInException(AiSignInProblem.failed);
    }
    final scope = body!['scope'];
    if (scope is String && !scope.split(' ').contains(_planScope)) {
      throw const AiSignInException(AiSignInProblem.planNotShared);
    }
    await _save({
      'device_id': device,
      'client_id': clientId,
      'email': claims?['email'],
      ..._tokens(body),
    });
  }

  /// A token to send with a request, renewed when it is about to run out.
  Future<String> accessToken() async {
    final account = await _load();
    final token = account['access_token'];
    final until = account['expires_at'];
    if (token is String &&
        until is int &&
        until - _now().millisecondsSinceEpoch > 60000) {
      return token;
    }
    // Each renewal replaces the refresh token, so only one runs at a time.
    return _refreshing ??= _refresh(
      account,
    ).whenComplete(() => _refreshing = null);
  }

  Future<String> _refresh(Map<String, Object?> account) async {
    final refreshToken = account['refresh_token'];
    final clientId = account['client_id'];
    if (refreshToken is! String || clientId is! String) {
      throw const LyricsAiException(LyricsAiErrorKind.signedOut);
    }
    final (:status, :body) = await _post({
      'grant_type': 'refresh_token',
      'client_id': clientId,
      'refresh_token': refreshToken,
      'resource': _resource,
    });
    if (status == 200 && body?['access_token'] is String) {
      final renewed = {...account, ..._tokens(body!)};
      await _save(renewed);
      return renewed['access_token']! as String;
    }
    final error = jsonEncode(body);
    if (_signedOutErrors.any(error.contains)) {
      // The registration stays, for signing in to the same account again.
      await _save(
        {...account}
          ..remove('access_token')
          ..remove('refresh_token'),
      );
      throw const LyricsAiException(LyricsAiErrorKind.signedOut);
    }
    throw LyricsAiException(LyricsAiErrorKind.service, detail: 'HTTP $status');
  }

  /// Forgets the sign-in here and asks OpenAI to end it.
  Future<void> signOut() async {
    final account = await _load();
    await _save({'device_id': ?account['device_id']});
    final token = account['refresh_token'];
    final clientId = account['client_id'];
    if (token is! String || clientId is! String) return;
    try {
      final config = await _client
          .get(Uri.https(_authority, '/.well-known/openid-configuration'))
          .timeout(const Duration(seconds: 15));
      final endpoint = _json(config.body)?['revocation_endpoint'];
      final uri = endpoint is String ? Uri.tryParse(endpoint) : null;
      if (uri == null || uri.scheme != 'https' || uri.host != _authority) {
        return;
      }
      await _client
          .post(
            uri,
            body: {
              'token': token,
              'token_type_hint': 'refresh_token',
              'client_id': clientId,
            },
          )
          .timeout(const Duration(seconds: 15));
    } catch (error) {
      _log.w('Could not end the ChatGPT session: ${error.runtimeType}');
    }
  }

  Map<String, Object?> _tokens(Map<String, Object?> body) {
    final lasts = body['expires_in'];
    return {
      'access_token': body['access_token'],
      'refresh_token': ?body['refresh_token'],
      'id_token': ?body['id_token'],
      'expires_at':
          _now().millisecondsSinceEpoch +
          (lasts is num ? lasts.toInt() : 3600) * 1000,
    };
  }

  Future<({int status, Map<String, Object?>? body})> _post(
    Map<String, String> fields, {
    bool endsSignIn = false,
  }) async {
    Future<http.Response> send() => _client
        .post(Uri.https(_authority, _tokenPath), body: fields)
        .timeout(const Duration(seconds: 30));
    try {
      final response = await (endsSignIn ? _finishSignIn(send) : send());
      return (status: response.statusCode, body: _json(response.body));
    } on TimeoutException {
      throw const LyricsAiException(LyricsAiErrorKind.timeout);
    } on http.ClientException {
      throw const LyricsAiException(LyricsAiErrorKind.network);
    } on IOException {
      throw const LyricsAiException(LyricsAiErrorKind.network);
    }
  }

  /// What an ID token says. It came straight from OpenAI over HTTPS, so its
  /// signature needs no check.
  static Map<String, Object?>? _claims(Object? idToken) {
    final parts = idToken is String ? idToken.split('.') : const <String>[];
    if (parts.length != 3) return null;
    try {
      return _json(
        utf8.decode(base64Url.decode(base64Url.normalize(parts[1]))),
      );
    } on FormatException {
      return null;
    }
  }

  static String _uuid() {
    final random = Random.secure();
    final bytes = [for (var i = 0; i < 16; i++) random.nextInt(256)];
    bytes[6] = bytes[6] & 0x0f | 0x40;
    bytes[8] = bytes[8] & 0x3f | 0x80;
    final hex = [for (final b in bytes) b.toRadixString(16).padLeft(2, '0')];
    return [
      hex.sublist(0, 4),
      hex.sublist(4, 6),
      hex.sublist(6, 8),
      hex.sublist(8, 10),
      hex.sublist(10),
    ].map((part) => part.join()).join('-');
  }
}
