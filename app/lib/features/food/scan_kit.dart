import '../../food/open_food.dart';
import '../../wake/wake.dart';
import 'plate.dart';
import 'scanner.dart';

// ohne sie fehlt „Scannen“, ohne plates „Foto“ beim Eintragen
typedef ScanKit = ({OpenFood web, Waker waker, Scanner Function() scanner, Plates? plates});
