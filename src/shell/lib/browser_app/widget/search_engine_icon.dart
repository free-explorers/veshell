import 'package:material_ui/material_ui.dart';
import 'package:shell/browser_app/model/browser_url.dart';

/// [engine]'s logo: its site's own icon, shipped with the shell
/// (`assets/search_engine_<name>.png`).
class SearchEngineIcon extends StatelessWidget {
  const SearchEngineIcon({required this.engine, this.size = 20, super.key});

  final BrowserSearchEngine engine;
  final double size;

  @override
  Widget build(BuildContext context) => Image.asset(
    'assets/search_engine_${engine.name}.png',
    width: size,
    height: size,
  );
}
