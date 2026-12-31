import 'package:flutter_driver/driver_extension.dart';
import 'package:yuri300/main.dart' as app;

/// MCP interaction entrypoint; the production entrypoint stays driver-free.
// app.main() 返回 void，不能 await（analyze: use_of_void_result）。
void main() {
  enableFlutterDriverExtension();
  app.main();
}
