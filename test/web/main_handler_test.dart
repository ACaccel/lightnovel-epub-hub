import 'package:lightnovel_epub_hub/web/main_handler.dart';
import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';
import 'package:test/test.dart';

void main() {
  late Handler handler;

  setUp(() {
    final api = Router()
      ..get('/api/thing', (Request _) => Response.ok('thing'))
      ..get(
        '/files/<id>',
        (Request _, String id) => Response(404, body: '找不到這個檔案'),
      )
      ..all(
        '/api/<ignored|.*>',
        (Request _) => Response(404, body: '找不到這個 API'),
      );
    final catalog = Router()
      ..get('/opds', (Request _) => Response.ok('catalog'));
    handler = mainHandler(
      api: api.call,
      catalog: catalog.call,
      webUi: (request) => request.url.path == 'app.js'
          ? Response.ok('ui')
          : Response.notFound('Not Found'),
    );
  });

  Future<Response> get(String path, {String method = 'GET'}) => Future.value(
    handler(Request(method, Uri.parse('http://localhost$path'))),
  );

  test('a 404 that a route answered keeps its message', () async {
    final file = await get('/files/7');
    expect(file.statusCode, 404);
    expect(await file.readAsString(), '找不到這個檔案');

    final unknown = await get('/api/nothing');
    expect(unknown.statusCode, 404);
    expect(await unknown.readAsString(), '找不到這個 API');
  });

  test(
    'a request no router has a route for reaches the next handler',
    () async {
      expect(await (await get('/api/thing')).readAsString(), 'thing');
      expect(await (await get('/opds')).readAsString(), 'catalog');
      expect(await (await get('/app.js')).readAsString(), 'ui');
      expect((await get('/missing.js')).statusCode, 404);
    },
  );
}
