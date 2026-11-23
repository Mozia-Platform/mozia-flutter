import 'package:http/http.dart' as http;
import 'package:mozia_flutter/mozia_flutter.dart';
import 'package:test/test.dart';

/// FIX-02C — the server validates signup with `name`, `email`, `password` and
/// `confirmed`, so the exact body matters: a missing `password_confirmation` is a 422,
/// not a soft warning. These assert what actually goes on the wire.
void main() {
  group('SignupParams serialisation', () {
    test('sends exactly the fields the server validates', () {
      const params = SignupParams(
        name: 'Ada Lovelace',
        email: 'ada@example.test',
        password: 'correct-horse',
        passwordConfirmation: 'correct-horse',
      );

      expect(params.toJson(), <String, dynamic>{
        'name': 'Ada Lovelace',
        'email': 'ada@example.test',
        'password': 'correct-horse',
        'password_confirmation': 'correct-horse',
      });
    });

    test('passwordConfirmation goes out as password_confirmation', () {
      const params = SignupParams(
        name: 'Ada',
        email: 'ada@example.test',
        password: 'correct-horse',
        passwordConfirmation: 'correct-horse',
      );

      // The whole defect was that this key never reached the server.
      expect(params.toJson().containsKey('password_confirmation'), isTrue);
      expect(params.toJson().containsKey('passwordConfirmation'), isFalse);
    });

    test('a mismatched confirmation is sent as given, for the server to reject',
        () {
      const params = SignupParams(
        name: 'Ada',
        email: 'ada@example.test',
        password: 'correct-horse',
        passwordConfirmation: 'something-else',
      );

      final json = params.toJson();

      // The SDK must not paper over a mismatch by copying password across.
      expect(json['password'], 'correct-horse');
      expect(json['password_confirmation'], 'something-else');
    });

    test('no legacy username or data field is sent', () {
      const params = SignupParams(
        name: 'Ada',
        email: 'ada@example.test',
        password: 'correct-horse',
        passwordConfirmation: 'correct-horse',
      );

      // These were the fields the SDK used to send, and the server never accepted them.
      expect(params.toJson().containsKey('username'), isFalse);
      expect(params.toJson().containsKey('data'), isFalse);
    });

    test('device info is converted to the snake_case the server accepts', () {
      const params = SignupParams(
        name: 'Ada',
        email: 'ada@example.test',
        password: 'correct-horse',
        passwordConfirmation: 'correct-horse',
        deviceInfo: DeviceInfo(
            deviceName: 'Pixel 8', os: 'Android 14', browser: 'Chrome'),
      );

      expect(params.toJson()['device_info'], <String, dynamic>{
        'device_name': 'Pixel 8',
        'os': 'Android 14',
        'browser': 'Chrome',
      });
    });

    test('device info is omitted entirely when not given', () {
      const params = SignupParams(
        name: 'Ada',
        email: 'ada@example.test',
        password: 'correct-horse',
        passwordConfirmation: 'correct-horse',
      );

      expect(params.toJson().containsKey('device_info'), isFalse);
    });

    test('an empty device info is omitted rather than sent as an empty object',
        () {
      const params = SignupParams(
        name: 'Ada',
        email: 'ada@example.test',
        password: 'correct-horse',
        passwordConfirmation: 'correct-horse',
        deviceInfo: DeviceInfo(),
      );

      expect(params.toJson().containsKey('device_info'), isFalse);
    });
  });

  group('LoginParams serialisation', () {
    test('sends email and password, and no username', () {
      const params =
          LoginParams(email: 'ada@example.test', password: 'correct-horse');

      expect(params.toJson(), <String, dynamic>{
        'email': 'ada@example.test',
        'password': 'correct-horse',
      });
    });

    test('device info is carried through on login too', () {
      const params = LoginParams(
        email: 'ada@example.test',
        password: 'correct-horse',
        deviceInfo: DeviceInfo(deviceName: 'iPhone 15', os: 'iOS 17'),
      );

      expect(params.toJson()['device_info'], <String, dynamic>{
        'device_name': 'iPhone 15',
        'os': 'iOS 17',
      });
    });
  });

  group('MoziaError tolerates whatever error body arrives', () {
    http.Response respond(String body) => http.Response(body, 422);

    test('an empty errors array does not crash the client', () {
      // The server answers `"errors": []` when it has nothing to say for a field. A
      // hard cast to Map threw a TypeError from inside the error path, so the client
      // crashed instead of reporting the failure it had been handed.
      final error = MoziaError.fromResponse(
        respond(
            '{"message":"Validation failed.","code":"VALIDATION_ERROR","errors":[]}'),
      );

      expect(error.status, 422);
      expect(error.message, 'Validation failed.');
      expect(error.errors, isEmpty);
    });

    test('a populated errors map is read', () {
      final error = MoziaError.fromResponse(
        respond(
            '{"message":"Validation failed.","errors":{"email":["This email is already registered for this app."]}}'),
      );

      expect(error.errors!['email'],
          ['This email is already registered for this app.']);
    });

    test('a scalar error value is accepted rather than throwing', () {
      final error = MoziaError.fromResponse(
        respond('{"message":"Validation failed.","errors":{"email":"taken"}}'),
      );

      expect(error.errors!['email'], ['taken']);
    });

    test('a missing errors key is fine', () {
      final error =
          MoziaError.fromResponse(respond('{"message":"Server error"}'));

      expect(error.errors, isEmpty);
      expect(error.message, 'Server error');
    });
  });

  group('AuthResponse parsing', () {
    test('reads the user and session the server returns on signup', () {
      final response = AuthResponse.fromJson(<String, dynamic>{
        'success': true,
        'data': <String, dynamic>{
          'user': <String, dynamic>{
            'id': 1,
            'name': 'Ada',
            'email': 'ada@example.test',
            'email_verified_at': null,
          },
          'session_token': 'mz_session_test',
          'session': <String, dynamic>{
            'id': 9,
            'expires_at': '2026-12-01T00:00:00.000Z'
          },
        },
        'message': 'Account created successfully.',
      });

      expect(response.data.sessionToken, 'mz_session_test');
      expect(response.data.user.id, 1);
      expect(response.data.user.email, 'ada@example.test');
    });
  });
}
