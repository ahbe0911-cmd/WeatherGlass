# Persian dashboard upgrade

This branch redesigns the existing MeteoredDetailsScreen, reached from the home screen's extended weather shortcut. Original home, controller, background refresh, archive and existing test files are unchanged.

- Light RTL theme, bundled Vazirmatn, indigo hero, 48 hourly slots, six compact daily cards and detailed 14-day forecast.
- High-accuracy foreground location with a timeout, OS reverse geocoding, displayed accuracy, explicit manual city selection, no silent Tehran fallback.
- Missing numeric values are represented by a dash rather than zero. Weather codes control icons; high precipitation probability is identified as model guidance, not an official warning.
- Existing radar and AQI tabs remain. Cache invalidated on location changes; last fetch time and cached state shown.
- GPS accuracy does not guarantee forecast resolution. Android permissions and geocoder availability apply.

Validation: Flutter analysis, tests and APK build are provided by existing pull_request workflow. Device GPS, permission denial, city switching, offline cache, RTL overflow, radar and AQI should be manually verified before merging. The original Today/Weekly/Settings screens are still reachable as before and are not redesigned by this change.
