import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../data/db.dart';
import '../../data/learn.dart';
import '../../theme.dart';
import 'packs.dart';

class MorselText extends StatelessWidget {
  const MorselText({super.key, required this.morsel, this.short = false});

  final MorselRow morsel;
  final bool short;

  Future<void> _open(BuildContext context, PackSource source) async {
    var opened = false;
    try {
      opened = await launchUrl(Uri.parse(source.url), mode: LaunchMode.externalApplication);
    } on PlatformException {
      // ohne Browser, gleich gesagt
    }
    if (!opened && context.mounted) snack(context, 'Die Seite ließ sich nicht öffnen.');
  }

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    final soft = type.bodySmall!.copyWith(color: Palette.of(context).inkSoft);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Semantics(header: true, child: Text(morsel.title, style: type.headlineSmall)),
        for (final part in short ? [morsel.short] : morsel.body.split('\n\n')) ...[
          const SizedBox(height: 12),
          Text(part, style: type.bodyLarge!.copyWith(height: 1.55)),
        ],
        const SizedBox(height: 16),
        Text('Von Claude geschrieben. Kann Fehler enthalten.', style: soft),
        for (final source in sourcesOf(morsel))
          Semantics(
            link: true,
            child: InkWell(
              onTap: () => _open(context, source),
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 48),
                child: Row(
                  children: [
                    Icon(Icons.open_in_new_rounded, size: iconSize(context, 18)),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('Quelle: ${source.title}', style: type.labelMedium),
                            Text(Uri.decodeFull(source.url).replaceFirst('https://', ''), style: soft),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
      ],
    );
  }
}
