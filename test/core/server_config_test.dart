import 'package:flutter_test/flutter_test.dart';
import 'package:smart_commr/features/auth/data/server_config.dart';

void main() {
  group('ServerConfig.normalize', () {
    test('canonical outputs carry no path, query, or dangling separators',
        () {
      // Regression: uri.replace(query: '') left "host:8000?" and request
      // paths were swallowed into the query string (POST /? → CSRF 403).
      expect(ServerConfig.normalize('http://192.168.100.4:8000'),
          'http://192.168.100.4:8000');
      expect(ServerConfig.normalize('commr.my-org.ng'),
          'https://commr.my-org.ng');
      expect(ServerConfig.normalize('https://commr.my-org.ng/'),
          'https://commr.my-org.ng');
      expect(ServerConfig.normalize('https://commr.my-org.ng/some/path?x=1'),
          'https://commr.my-org.ng');
      expect(ServerConfig.normalize('https://commr.my-org.ng:443'),
          'https://commr.my-org.ng');
      expect(ServerConfig.normalize(' commr.my-org.ng '),
          'https://commr.my-org.ng');
      for (final normalized in [
        ServerConfig.normalize('http://10.0.2.2:8000')!,
        ServerConfig.normalize('commr.my-org.ng')!,
      ]) {
        expect(normalized.contains('?'), isFalse);
        expect(normalized.endsWith('/'), isFalse);
      }
    });

    test('garbage is rejected', () {
      expect(ServerConfig.normalize(''), isNull);
      expect(ServerConfig.normalize('not a url at all'), isNull);
      expect(ServerConfig.normalize('ftp://host.ng'), isNull);
      expect(ServerConfig.normalize('https://bareword'), isNull);
      expect(ServerConfig.normalize('http://'), isNull);
    });

    test('localhost allowed for development', () {
      expect(ServerConfig.normalize('http://localhost:8000'),
          'http://localhost:8000');
    });
  });
}
