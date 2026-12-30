import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';

/// The main port's handler: [api], then [catalog], then the web UI.
///
/// Only a router that has no route for the request passes it on. A 404 that
/// a route answered itself (an unknown file, an unsupported source) is the
/// answer, with its message; passing it on would replace it with the static
/// handler's bare "Not Found".
Handler mainHandler({
  required Handler api,
  required Handler catalog,
  required Handler webUi,
}) => Cascade(
  shouldCascade: (response) => identical(response, Router.routeNotFound),
).add(api).add(catalog).add(webUi).handler;
