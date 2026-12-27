import 'package:material_ui/material_ui.dart';

import '../theme.dart';
import 'release.dart';
import 'update_run.dart';
import 'updater.dart';

const _hitches = {
  Hitch.offline: 'Kein Netz. Schalte WLAN oder mobile Daten ein und versuch es noch mal.',
  Hitch.server: 'Der Server für Updates antwortet gerade nicht. Versuch es später noch mal.',
  Hitch.garbled: 'Der Server für Updates schickt gerade etwas Unlesbares. Versuch es später noch mal.',
  Hitch.cut: 'Das Laden ist abgebrochen. Versuch es noch mal.',
  Hitch.checksum: 'Das Update ist beschädigt angekommen. Versuch es noch mal, dann lädt es neu.',
  Hitch.noSpace: 'Zu wenig Platz auf dem Handy. Mach etwas frei und versuch es noch mal.',
  Hitch.wakeSoon: 'In der nächsten Stunde klingelt dein Wecker. Danach geht das Update.',
  Hitch.notAllowed: 'Kriegich darf noch keine Updates installieren.',
  Hitch.blocked:
      'Dein Handy hat das Update blockiert. Auf dem Samsung kann das an „Automatische Sperre“ in den '
      'Android-Einstellungen liegen.',
  Hitch.failed: 'Das Update hat nicht geklappt. Es hat sich nichts geändert.',
};

// braucht weder DB noch Rust, steht darum auch auf den Sackgassen beim Start
class UpdatePanel extends StatefulWidget {
  const UpdatePanel(this.run, {super.key});

  final UpdateRun run;

  @override
  State<UpdatePanel> createState() => _UpdatePanelState();
}

class _UpdatePanelState extends State<UpdatePanel> {
  @override
  void initState() {
    super.initState();
    widget.run.readVersion();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(listenable: widget.run, builder: (context, _) => _show());

  Widget _show() {
    final run = widget.run;
    final p = Palette.of(context);
    final type = Theme.of(context).textTheme;
    final note = type.bodySmall!.copyWith(color: p.inkSoft);

    Widget say(String text) => Semantics(liveRegion: true, child: Text(text, style: type.bodyLarge));
    VoidCallback? tap(VoidCallback go) => run.busy ? null : go;
    Widget searchPill() => OutlinedButton(onPressed: tap(run.search), child: const Text('Nach Update suchen'));

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (run.code case final code?) ...[
          Text('Version 1.0.$code', style: type.titleMedium),
          const SizedBox(height: 4),
        ],
        ...switch (run.stage) {
          Idle() => [const SizedBox(height: 4), searchPill()],
          Searching() => [say('Sucht nach einem Update …'), const SizedBox(height: 12), searchPill()],
          UpToDate() => [say('Kriegich ist aktuell.'), const SizedBox(height: 12), searchPill()],
          Offer(:final release) => [
            say('Version ${release.name} ist da.'),
            for (final line in release.news)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(line, style: type.bodyMedium!.copyWith(color: p.inkSoft)),
              ),
            const SizedBox(height: 12),
            FilledButton(onPressed: tap(() => run.update(release)), child: const Text('Aktualisieren')),
            const SizedBox(height: 8),
            Text('${release.mb} MB. Kriegich schließt sich dabei. Öffne es danach wieder.', style: note),
          ],
          Metered(:final release) => [
            say('Du bist nicht im WLAN. Das Update hat ${release.mb} MB.'),
            const SizedBox(height: 12),
            FilledButton(
              onPressed: tap(() => run.update(release, overMobile: true)),
              child: const Text('Trotzdem laden'),
            ),
          ],
          NeedsRight() => [
            say('Android fragt einmal, ob Kriegich Apps installieren darf. Das gilt nur für Updates von Kriegich.'),
            const SizedBox(height: 12),
            FilledButton(onPressed: tap(run.allow), child: const Text('Erlauben')),
          ],
          final Loading loading => [_Progress(loading)],
          Installing(handedOver: false) => [say('Übergibt das Update an Android …')],
          Installing() => [
            say('Android installiert das Update. Kriegich schließt sich dabei. Öffne es danach wieder.'),
          ],
          Stopped(:final error, :final release) => [
            say(_hitches[error.hitch]!),
            if (error.detail case final detail?) ...[const SizedBox(height: 4), Text(detail, style: note)],
            const SizedBox(height: 12),
            OutlinedButton(
              // an blocked und failed kann die Version selbst schuld sein, vielleicht gibt es schon eine neuere
              onPressed: tap(switch (error.hitch) {
                Hitch.failed || Hitch.blocked => run.search,
                _ => release == null ? run.search : () => run.update(release),
              }),
              child: const Text('Noch mal versuchen'),
            ),
          ],
        },
      ],
    );
  }
}

class _Progress extends StatelessWidget {
  const _Progress(this.loading);

  final Loading loading;

  Release get _release => loading.release;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final type = Theme.of(context).textTheme;
    return Semantics(
      container: true,
      label: 'Lädt Version ${_release.name}',
      value: '${loading.percent} Prozent',
      excludeSemantics: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'Lädt Version ${_release.name}: ${loading.bytes >> 20} von ${_release.mb} MB',
            style: type.bodyLarge!.copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
          ),
          const SizedBox(height: 8),
          LinearProgressIndicator(
            value: loading.bytes / _release.size,
            minHeight: 4,
            color: p.ink,
            backgroundColor: p.chip,
            borderRadius: const BorderRadius.all(Radius.circular(2)),
          ),
          const SizedBox(height: 8),
          Text(
            'Kriegich schließt sich beim Installieren. Öffne es danach wieder.',
            style: type.bodySmall!.copyWith(color: p.inkSoft),
          ),
        ],
      ),
    );
  }
}
