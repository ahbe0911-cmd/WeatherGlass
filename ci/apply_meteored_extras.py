#!/usr/bin/env python3
"""Install the full dashboard as the default screen and retain the original glass view."""
from pathlib import Path
import shutil

root = Path("weather_glass_project")
target = root / "lib/presentation/screens/meteored_details_screen.dart"
shutil.copyfile(Path("ci/meteored_details_screen.dart"), target)

# Keep the original WeatherHomeScreen intact; it is opened from dashboard settings.
main = root / "lib/main.dart"
src = main.read_text(encoding="utf-8")
def required_replace(text, old, new):
    if old not in text:
        raise SystemExit("Required patch anchor missing: " + old)
    return text.replace(old, new, 1)
src = required_replace(src, "import 'presentation/screens/weather_home_screen.dart';",
    "import 'presentation/screens/meteored_details_screen.dart';")
src = required_replace(src, "import 'core/theme/app_theme.dart';\n", "")
src = required_replace(src, "theme: AppTheme.dark,",
    "theme: ThemeData(useMaterial3: true, fontFamily: 'Vazirmatn', colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xff24358b), brightness: Brightness.light)),")
src = required_replace(src, "child: WeatherHomeScreen(),", "child: MeteoredDetailsScreen(),")
main.write_text(src, encoding="utf-8")

location = root / "lib/data/services/location_service.dart"
src = location.read_text(encoding="utf-8")
src = required_replace(src, "final saved = _readSavedCoordinates();",
    """final saved = _readSavedCoordinates();
    if (saved != null && _preferences.getBool('meteored_location_selected') == true &&
        _preferences.getBool('meteored_follow_gps') == false) {
      return LocationResult(coordinates: saved);
    }""")
location.write_text(src, encoding="utf-8")

pubspec = root / "pubspec.yaml"
yaml = pubspec.read_text(encoding="utf-8")
for name, version in (
    ("flutter_map", "^7.0.2"),
    ("latlong2", "^0.9.1"),
    ("geocoding", "4.0.0"),
):
    if name + ":" not in yaml:
        if "dev_dependencies:" not in yaml:
            raise SystemExit("pubspec.yaml has no dev_dependencies anchor")
        yaml = yaml.replace("dev_dependencies:",
            "  " + name + ": " + version + "\n\ndev_dependencies:", 1)
pubspec.write_text(yaml, encoding="utf-8")
print("Full weather dashboard is now the default; glass view preserved in settings.")
