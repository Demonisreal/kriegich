import '../packs.dart';

const space = <PackMorsel>[
  (
    title: 'Sonnenlicht ist acht Minuten alt',
    short:
        'Das Licht der Sonne braucht gut acht Minuten bis zur Erde. '
        'Du siehst sie also immer so, wie sie vor gut acht Minuten war.',
    body:
        'Wenn dir die Sonne ins Gesicht scheint, war dieses Licht schon eine Weile unterwegs. Für den Weg von der '
        'Sonne zur Erde braucht es gut acht Minuten. Du siehst die Sonne also nie so, wie sie jetzt gerade ist, '
        'sondern so, wie sie vor gut acht Minuten war.\n\n'
        'Langsam ist Licht trotzdem nicht. Einen Kilometer schafft es in etwa drei Mikrosekunden, das sind drei '
        'Millionstel einer Sekunde. Die Sonne ist einfach sehr weit weg.\n\n'
        'Dass sie am Himmel so klein wirkt, täuscht deshalb. Ihr Durchmesser beträgt etwa 1,4 Millionen Kilometer. '
        'Nebeneinander würden rund 109 Erden hineinpassen. In ihr steckt fast die ganze Masse des Sonnensystems, '
        'nämlich 99,86 Prozent. Alle Planeten, Monde und Kometen zusammen teilen sich den kleinen Rest.\n\n'
        'Ihre Energie gewinnt die Sonne tief in ihrem Inneren. Dort verschmilzt Wasserstoff zu Helium, und was dabei '
        'frei wird, kommt am Ende als Licht und Wärme bei uns an.',
    sources: [
      (title: 'Sonne – Wikipedia', url: 'https://de.wikipedia.org/wiki/Sonne'),
      (title: 'Lichtgeschwindigkeit – Wikipedia', url: 'https://de.wikipedia.org/wiki/Lichtgeschwindigkeit'),
    ],
  ),
  (
    title: 'Der Mond zeigt uns immer dieselbe Seite',
    short:
        'Der Mond dreht sich genau einmal um sich selbst, während er einmal um die Erde läuft. '
        'Darum sehen wir immer dieselbe Seite.',
    body:
        'Egal, wann du zum Mond schaust: Die dunklen Flecken sitzen immer an derselben Stelle. Das liegt nicht daran, '
        'dass der Mond sich nicht dreht. Er dreht sich, aber genau so langsam, dass eine Drehung so lange dauert wie '
        'ein Umlauf um die Erde. Das nennt man gebundene Rotation.\n\n'
        'Du kannst das ausprobieren. Geh einmal um einen Tisch herum und schau dabei die ganze Zeit zur Tischmitte. '
        'Am Ende hast du dich selbst einmal um dich gedreht, aber der Tisch hat immer nur dein Gesicht gesehen.\n\n'
        'Ganz streng ist es nicht. Der Mond scheint von uns aus leicht zu schwanken, dadurch sehen wir an den Rändern '
        'manchmal ein kleines Stück mehr. Insgesamt lassen sich von der Erde aus fast 59 Prozent seiner Oberfläche '
        'sehen.\n\n'
        'Die Rückseite ist übrigens nicht immer dunkel. Bei Neumond wird sie ganz von der Sonne beschienen.',
    sources: [
      (title: 'Mond – Wikipedia', url: 'https://de.wikipedia.org/wiki/Mond'),
      (title: 'Gebundene Rotation – Wikipedia', url: 'https://de.wikipedia.org/wiki/Gebundene_Rotation'),
    ],
  ),
  (
    title: 'Warum Polarlichter meist grün sind',
    short:
        'Das Grün kommt von Sauerstoff in etwa 120 Kilometern Höhe. '
        'Geladene Teilchen, die von der Sonne kommen, bringen ihn zum Leuchten.',
    body:
        'Von der Sonne strömen ständig geladene Teilchen ins All, der Sonnenwind. Das Magnetfeld der Erde lenkt sie in '
        'weitem Bogen um uns herum. Bei heftigen Ausbrüchen auf der Sonne wird dieses Magnetfeld gestört. Dann treffen '
        'in der Nähe der Pole geladene Teilchen hoch oben auf die Luft und regen sie zum Leuchten an.\n\n'
        'Welche Farbe entsteht, hängt davon ab, was getroffen wird und in welcher Höhe. Sauerstoff in etwa 120 '
        'Kilometern Höhe leuchtet grün, das ist die häufigste Farbe. Weiter oben, in etwa 250 Kilometern, leuchtet '
        'Sauerstoff rot. Blaues und violettes Licht kommt von Stickstoff.\n\n'
        'Im Norden heißt die Erscheinung Nordlicht, im Süden Südlicht. Beides ist dasselbe. Und die Erde ist damit '
        'nicht allein: Auch auf anderen Planeten wurden schon Polarlichter beobachtet.\n\n'
        'Nach einem heftigen Ausbruch dauert es etwa zwei Tage, bis die Teilchen bei uns ankommen.',
    sources: [(title: 'Polarlicht – Wikipedia', url: 'https://de.wikipedia.org/wiki/Polarlicht')],
  ),
  (
    title: 'Auf der Venus dauert die Drehung länger als das Jahr',
    short:
        'Die Venus braucht 243 Erdentage für eine Drehung um sich selbst, '
        'aber nur knapp 225 für einen Umlauf um die Sonne.',
    body:
        'Auf der Erde ist es einfach: Sie dreht sich einmal am Tag und läuft einmal im Jahr um die Sonne. Bei der '
        'Venus ist es umgekehrt. Für eine Drehung um sich selbst braucht sie 243 Erdentage. Einmal um die Sonne '
        'schafft sie es in knapp 225. Die Drehung dauert also länger als das Jahr.\n\n'
        'Dazu kommt, dass sie sich andersherum dreht als die Erde und die meisten anderen Planeten. Könnte man auf der '
        'Venus durch die Wolken schauen, ginge die Sonne im Westen auf und im Osten unter. Jahreszeiten gibt es dort '
        'kaum, weil ihre Achse fast gerade steht.\n\n'
        'Von uns aus ist die Venus leicht zu finden. Sie ist der hellste Planet am Himmel. Man sieht sie nur am Morgen '
        'oder am Abend, nie um Mitternacht. Daher hat sie zwei alte Namen: Morgenstern und Abendstern.',
    sources: [(title: 'Venus (Planet) – Wikipedia', url: 'https://de.wikipedia.org/wiki/Venus_(Planet)')],
  ),
  (
    title: 'Die Ringe des Saturn sind erstaunlich dünn',
    short:
        'Die Ringe des Saturn reichen weit ins All hinaus, sind aber nur etwa 10 bis 100 Meter dick. Sie bestehen aus '
        'unzähligen Brocken.',
    body:
        'Auf Bildern sehen die Ringe des Saturn aus wie eine feste Scheibe. Tatsächlich sind es unzählige einzelne '
        'Brocken aus Eis und Gestein. Jeder davon zieht seine eigene Bahn um den Planeten. Die kleinsten sind so fein '
        'wie Staub.\n\n'
        'Überraschend ist, wie flach das Ganze ist. Die Ringe reichen weit ins All hinaus, dick sind sie aber nur etwa '
        '10 bis 100 Meter. Schaut man von der Erde aus genau auf ihre Kante, sind sie fast nicht zu sehen.\n\n'
        'Der Erste, der sie sah, wusste nicht, was er vor sich hatte. Galileo Galilei schaute 1610 mit seinem Fernrohr '
        'zum Saturn und glaubte, an beiden Seiten runde Ausbuchtungen zu sehen, eine Art Henkel. Erst 45 Jahre später '
        'beschrieb Christiaan Huygens sie richtig, nämlich als Ringe.\n\n'
        'Der Saturn selbst hat auch eine Besonderheit. Im Durchschnitt ist sein Material leichter als Wasser. Das gilt '
        'für keinen anderen Planeten im Sonnensystem.',
    sources: [
      (title: 'Ringe des Saturn – Wikipedia', url: 'https://de.wikipedia.org/wiki/Ringe_des_Saturn'),
      (title: 'Saturn (Planet) – Wikipedia', url: 'https://de.wikipedia.org/wiki/Saturn_(Planet)'),
    ],
  ),
  (
    title: 'Sternschnuppen sind kleiner, als man denkt',
    short:
        'Die meisten Sternschnuppen entstehen durch Teilchen, die kleiner sind als ein Millimeter. '
        'Sie verglühen in etwa 80 Kilometern Höhe.',
    body:
        'Eine Sternschnuppe hat mit Sternen nichts zu tun. Es ist ein kleines Teilchen aus dem All, das in die Lufthülle '
        'der Erde gerät und dabei aufleuchtet. Die meisten dieser Teilchen sind kleiner als ein Millimeter.\n\n'
        'Dass man etwas so Kleines überhaupt sieht, liegt am Tempo. Viele sind mit 30 bis 70 Kilometern pro Sekunde '
        'unterwegs. In etwa 80 Kilometern Höhe sind sie verdampft. Das Leuchten dauert oft nur den Bruchteil einer '
        'Sekunde, deshalb ist eine Sternschnuppe meistens schon vorbei, wenn man jemandem davon erzählen will.\n\n'
        'Fachleute nennen das Leuchten Meteor. Größere Brocken überstehen den Weg manchmal und landen am Boden. Das, '
        'was dann dort liegt, heißt Meteorit.\n\n'
        'Zu manchen Zeiten im Jahr fallen besonders viele. Bekannt sind die Perseiden im August und die Geminiden im '
        'Dezember.',
    sources: [(title: 'Meteor – Wikipedia', url: 'https://de.wikipedia.org/wiki/Meteor')],
  ),
  (
    title: 'Auf dem Jupiter tobt ein sehr alter Sturm',
    short:
        'Der Große Rote Fleck auf dem Jupiter ist ein Wirbelsturm. '
        'Er wird seit 1878 durchgehend beobachtet und ist breiter als die Erde.',
    body:
        'Auf Bildern vom Jupiter fällt ein rötliches Oval auf, der Große Rote Fleck. Er ist kein Gebirge und kein '
        'Meer, sondern ein Wirbelsturm, der größte im Sonnensystem. Er ist breiter als die ganze Erde.\n\n'
        'Stürme auf der Erde sind nach Tagen oder Wochen vorbei. Dieser hier wird seit 1878 durchgehend beobachtet. '
        'Einen Fleck an dieser Stelle hat ein Astronom schon 1831 gesehen. Der Wind erreicht dort bis zu 680 Kilometer '
        'in der Stunde.\n\n'
        'Ganz gleich bleibt er nicht. Seit den 1920er Jahren wird er kleiner. Um 1880 war er etwa 40.000 Kilometer '
        'lang, im April 2017 waren es noch etwa 16.350.\n\n'
        'Der Fleck liegt auf der Südhalbkugel des Jupiter. Anders als viele Stürme auf der Erde ist er kein Tief, '
        'sondern ein Hoch.',
    sources: [(title: 'Großer Roter Fleck – Wikipedia', url: 'https://de.wikipedia.org/wiki/Gro%C3%9Fer_Roter_Fleck')],
  ),
  (
    title: 'Die Raumstation kann man vom Balkon aus sehen',
    short:
        'Die ISS zieht als sehr heller Punkt über den Himmel, ganz ohne Fernrohr zu sehen. '
        'Für eine Runde um die Erde braucht sie etwa 93 Minuten.',
    body:
        'Die Internationale Raumstation, kurz ISS, kreist in rund 400 Kilometern Höhe um die Erde. Sie ist dabei etwa '
        '28.800 Kilometer in der Stunde schnell und braucht für eine Runde ungefähr 93 Minuten. An einem Tag kommen so '
        'mehr als 15 Umrundungen zusammen.\n\n'
        'Mit etwas Glück siehst du sie selbst. Man braucht kein Fernrohr dafür. Sie taucht im Westen auf und zieht als '
        'sehr heller Punkt zügig über den Himmel, bis zu sechs Minuten lang. Anders als ein Flugzeug hat sie keine '
        'blinkenden Lichter.\n\n'
        'Groß ist sie auch, ungefähr 109 mal 51 mal 73 Meter. Gebaut wurde sie erst dort oben. Dafür waren rund 40 '
        'Flüge nötig, bei denen Stück für Stück hinaufgebracht und zusammengesetzt wurde.\n\n'
        'Seit dem 2. November 2000 ist immer jemand an Bord.',
    sources: [
      (
        title: 'Internationale Raumstation – Wikipedia',
        url: 'https://de.wikipedia.org/wiki/Internationale_Raumstation',
      ),
    ],
  ),
  (
    title: 'Voyager 1 ist weiter weg als alles, was wir sonst gebaut haben',
    short:
        'Die Sonde Voyager 1 flog 1977 los. Kein anderes Ding, das Menschen gebaut haben, ist so weit von der Erde '
        'entfernt.',
    body:
        'Am 5. September 1977 startete die Raumsonde Voyager 1. Sie sollte an Jupiter und Saturn vorbeifliegen, und '
        'das hat sie getan. Danach flog sie einfach weiter. Heute ist sie weiter von der Erde entfernt als alles '
        'andere, was Menschen je gebaut haben.\n\n'
        'Am 25. August 2012 kam sie als erstes von Menschen gebautes Ding im Raum zwischen den Sternen an. Ihre '
        'Schwester Voyager 2 war übrigens 16 Tage früher gestartet, nur auf einer anderen Bahn.\n\n'
        'An Bord ist eine vergoldete Datenplatte aus Kupfer. Darauf sind Bilder und Töne gespeichert, die von den '
        'Menschen erzählen. Ob sie je jemand findet, weiß niemand.\n\n'
        'Am 14. Februar 1990 machte die Sonde ihre letzten Bilder. Sechs Planeten sind darauf. Die Aufnahme der Erde '
        'heißt „Pale Blue Dot“, auf Deutsch blassblauer Punkt. Mehr als ein Punkt ist sie aus dieser Entfernung auch '
        'nicht.',
    sources: [(title: 'Voyager 1 – Wikipedia', url: 'https://de.wikipedia.org/wiki/Voyager_1')],
  ),
  (
    title: 'Der höchste Berg steht auf dem Mars',
    short:
        'Der Olympus Mons auf dem Mars ragt etwa 26 Kilometer über seine Umgebung. '
        'Er ist ein Vulkan und der höchste Berg im Sonnensystem.',
    body:
        'Der höchste bekannte Berg im Sonnensystem steht nicht auf der Erde, sondern auf dem Mars. Er heißt Olympus '
        'Mons und ragt etwa 26 Kilometer über die Ebene um ihn herum. Das ist fast dreimal so viel wie beim Mount '
        'Everest, der knapp neun Kilometer über den Meeresspiegel ragt.\n\n'
        'Trotzdem wäre er kein steiler Gipfel zum Klettern. Der Olympus Mons ist ein Schildvulkan. Solche Vulkane sind '
        'eher breit als steil und entstehen aus dünnflüssiger Lava, die weit auseinanderläuft. Sein Durchmesser '
        'beträgt fast 600 Kilometer, er ist also mehr als zwanzigmal so breit wie hoch. Auf der Erde sind zum Beispiel '
        'die Inseln von Hawaii aus dieser Art Vulkan entstanden.\n\n'
        '1971 erreichte die Raumsonde Mariner 9 den Mars, während dort ein riesiger Staubsturm tobte. Als sich der '
        'Staub langsam legte, waren die Gipfel der großen Vulkane das Erste, was man sehen konnte.',
    sources: [
      (title: 'Olympus Mons – Wikipedia', url: 'https://de.wikipedia.org/wiki/Olympus_Mons'),
      (title: 'Mount Everest – Wikipedia', url: 'https://de.wikipedia.org/wiki/Mount_Everest'),
      (title: 'Schildvulkan – Wikipedia', url: 'https://de.wikipedia.org/wiki/Schildvulkan'),
    ],
  ),
  (
    title: 'Warum Sterne funkeln und Planeten nicht',
    short:
        'Das Funkeln entsteht in unserer Luft, nicht am Stern. '
        'Planeten sind für uns keine Punkte, sondern winzige Scheiben, darum leuchten sie ruhig.',
    body:
        'Sterne selbst flackern nicht so, wie es von hier aussieht. Das Funkeln entsteht erst auf den letzten Kilometern, '
        'in der Luft der Erde. Dort ist ständig etwas in Bewegung, und das Licht wird dabei immer wieder ein kleines '
        'bisschen abgelenkt.\n\n'
        'Etwas Ähnliches siehst du am Boden eines Schwimmbeckens. Die Wellen an der Oberfläche lenken das Sonnenlicht, '
        'und unten tanzen helle Linien.\n\n'
        'Sterne sind so weit weg, dass sie auch in großen Fernrohren nur Punkte sind. Bei einem Punkt fällt jede kleine '
        'Ablenkung auf. Planeten sind viel näher. Sie sind für uns winzige Scheiben, und auf einer Scheibe gleichen sich '
        'die Schwankungen aus. Darum leuchten sie ruhig.\n\n'
        'Damit hast du eine einfache Probe für den Abendhimmel. Funkelt der helle Punkt, ist es wohl ein Stern. Am '
        'stärksten ist das Funkeln tief am Horizont, weil das Licht dort den längsten Weg durch die Luft hat.',
    sources: [
      (
        title: 'Szintillation (Astronomie) – Wikipedia',
        url: 'https://de.wikipedia.org/wiki/Szintillation_(Astronomie)',
      ),
    ],
  ),
  (
    title: 'Ein Komet hat nicht immer einen Schweif',
    short:
        'Weit draußen ist ein Komet nur ein dunkler Brocken von ein paar Kilometern. '
        'Der Schweif entsteht erst in der Nähe der Sonne.',
    body:
        'Die meiste Zeit ist ein Komet unscheinbar: ein Brocken aus Eis, Staub und Gestein, meist nur ein paar Kilometer '
        'groß. Man nennt Kometen deshalb gern schmutzige Schneebälle. Die meisten sind Reste aus der Zeit, in der das '
        'Sonnensystem entstanden ist.\n\n'
        'Erst wenn ein Komet der Sonne näher kommt, ändert sich das. Gas und Staub lösen sich und bilden eine Hülle, die '
        'viel größer ist als der Brocken selbst. Etwa innerhalb der Marsbahn bläst die Sonne einen Teil davon weg, und '
        'der Schweif entsteht. Genau genommen sind es zwei: ein schmaler aus Gas und ein breiterer, gebogener aus '
        'Staub.\n\n'
        'Manche Kometen kommen wieder. Der bekannteste ist der Halleysche Komet. Er wurde 1456, 1531, 1607 und 1682 '
        'gesehen, also immer nach 75 oder 76 Jahren.\n\n'
        'Der Staub, den Kometen auf ihrer Bahn verlieren, ist auch die Ursache der meisten Sternschnuppenschwärme.',
    sources: [(title: 'Komet – Wikipedia', url: 'https://de.wikipedia.org/wiki/Komet')],
  ),
  (
    title: 'So weit kannst du ohne Fernrohr sehen',
    short:
        'Die Andromedagalaxie ist rund 2,5 Millionen Lichtjahre entfernt. '
        'In einer sehr dunklen Nacht sieht man sie mit bloßem Auge.',
    body:
        'Das Entfernteste, was Menschen unter guten Bedingungen ohne Fernrohr sehen können, ist die Andromedagalaxie. Sie '
        'liegt im Sternbild Andromeda und ist rund 2,5 Millionen Lichtjahre weg.\n\n'
        'Ein Lichtjahr ist die Strecke, die Licht in einem Jahr zurücklegt. Das Licht der Andromedagalaxie, das heute '
        'bei uns ankommt, ist also vor etwa 2,5 Millionen Jahren losgeflogen. Wer sie anschaut, schaut in eine Zeit '
        'zurück, die lange vor unserer liegt.\n\n'
        'Eine Galaxie ist eine riesige Ansammlung von Sternen. Auch unsere Sonne gehört zu einer, der Milchstraße. Die '
        'Andromedagalaxie ist ihr ähnlich und unter den Spiralgalaxien die nächste Nachbarin. In ihrer Mitte sitzt ein '
        'Schwarzes Loch mit etwa 100 Millionen Mal so viel Masse wie die Sonne.\n\n'
        'Früher nannte man sie Andromedanebel. Erst in den 1920er Jahren konnte Edwin Hubble dort einzelne Sterne '
        'untersuchen und ihre Entfernung abschätzen.',
    sources: [(title: 'Andromedagalaxie – Wikipedia', url: 'https://de.wikipedia.org/wiki/Andromedagalaxie')],
  ),
  (
    title: 'Im Winter ist die Erde der Sonne am nächsten',
    short:
        'Anfang Januar ist die Erde der Sonne am nächsten. '
        'Dass es bei uns kalt ist, liegt an der schrägen Erdachse, nicht am Abstand.',
    body:
        'Es klingt verkehrt, ist aber so: Um den 3. Januar herum ist die Erde der Sonne am nächsten. Es sind dann etwa '
        '147,1 Millionen Kilometer. Trotzdem ist bei uns Winter.\n\n'
        'Mit dem Abstand haben die Jahreszeiten also nichts zu tun. Der Grund ist die Achse, um die sich die Erde dreht. '
        'Sie steht nicht senkrecht auf ihrer Bahn, sondern ist um etwa 23,4 Grad geneigt. Ein halbes Jahr lang ist die '
        'Nordhalbkugel mehr zur Sonne geneigt, die andere Hälfte des Jahres die Südhalbkugel.\n\n'
        'Das ändert zwei Dinge. Im Sommer steht die Sonne mittags höher, ihr Licht trifft steiler auf und wärmt stärker. '
        'Und die Tage sind länger. Im Winter ist es umgekehrt.\n\n'
        'Auf der Südhalbkugel sind die Jahreszeiten um ein halbes Jahr verschoben. Dort ist an Weihnachten Sommer.',
    sources: [(title: 'Jahreszeit – Wikipedia', url: 'https://de.wikipedia.org/wiki/Jahreszeit')],
  ),
];
