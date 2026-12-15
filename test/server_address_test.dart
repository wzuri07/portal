import 'package:flutter_test/flutter_test.dart';
import 'package:portal/api/api_client.dart';

void main() {
  test('IP sola: http y puerto 8000', () {
    expect(ApiClient.normalizeBase('192.168.1.20'), 'http://192.168.1.20:8000');
    expect(ApiClient.normalizeBase(' http://192.168.1.20/ '), 'http://192.168.1.20:8000');
  });
  test('respeta el puerto escrito', () {
    expect(ApiClient.normalizeBase('mi-servidor.local:9000'), 'http://mi-servidor.local:9000');
  });
  test('https se mantiene y usa el 443 si no hay puerto', () {
    expect(ApiClient.normalizeBase('https://portal.example.ts.net'), 'https://portal.example.ts.net');
    expect(ApiClient.normalizeBase('HTTPS://portal.example.com:8443/'), 'https://portal.example.com:8443');
  });
  test('rechaza direcciones raras', () {
    expect(() => ApiClient.normalizeBase('http://a b'), throwsA(isA<ApiException>()));
    expect(() => ApiClient.normalizeBase('servidor/ruta'), throwsA(isA<ApiException>()));
  });
}
