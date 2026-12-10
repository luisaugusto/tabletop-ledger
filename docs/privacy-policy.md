# Tabletop Ledger Privacy Policy

Tabletop Ledger stores your game titles, session dates, player names, scores, ratings, notes and photos in a journal on your device. The app requires no account. Distributed builds keep the journal on your device and have analytics and tracking turned off. Your iOS backup settings control whether the journal is included in device backups.

You can use the system photo picker to attach a photo you select. The app asks for camera permission when you choose **Take photo**. You can remove a photo by editing its session, or change camera permission in iOS Settings. If you share a recap, you choose where it goes and whether to include the photo. Deleting the app removes its local journal from the device.

Developers can explicitly turn on analytics in a simulator build seeded with a synthetic journal. An isolated PostHog test project can receive events for a new session save or opening Play Again. The event fields contain no journal content or stable identifiers. PostHog receives the connection's IP address for delivery, and the app disables geographic enrichment. Developers can stop collection by turning off the test setting and relaunching. The developer deletes the isolated test project after verification, within seven days of the first upload. [Product analytics test protocol](product-analytics.md)
