# Tracker connection, sync and scoring

This part of the app is ported from NOOP (`Strand/BLE/BLEManager.swift` and the packages in `Packages/`), used under the PolyForm Noncommercial License 1.0.0.

## What was wrong before

The earlier version could look connected without collecting anything:

- It never paired with the strap. On WHOOP 5.0 and MG it also subscribed before the encrypted pairing, which stops the strap from answering.
- It never set the strap's clock, and a strap with an unset clock does not store history.
- It stopped the whole session if one of several optional channels or replies was missing.
- It could not find a strap that iOS was already connected to.
- It read only heart rate from history, so it had nothing to calculate sleep or recovery from.

## Connection steps

| Step | Code |
| --- | --- |
| Reuse a strap iOS already holds, otherwise scan by service, then by name | `App/StrapLink.swift` |
| Read the standard heart rate, which works even if pairing fails | `Tracker/StandardHeartRate.swift` |
| Pair: a confirmed request on 4.0, the secure handshake on 5.0 and MG | `Tracker/StrapSession.swift` |
| Subscribe to the data channels once the link is encrypted | `Tracker/StrapSession.swift` |
| Read and set the strap clock | `Tracker/StrapSession.swift` |
| Request stored readings | `Tracker/StrapSession.swift`, `Tracker/SyncRules.swift` |
| Save each batch, then tell the strap it may clear it | `Tracker/HistoryReceiver.swift` |

A batch is acknowledged only after it is saved on the iPhone. If saving fails, the strap keeps the data and sends it again. Records in a format the app cannot decode are kept as raw data.

The app reconnects by itself after the strap goes out of range, and asks iOS to wake it for the strap in the background. iOS does not do that after you swipe the app away in the app switcher, so leave it running overnight or open it in the morning.

## Scoring

`Tracker/TrackerScoring.swift` scores the last 21 days with NOOP's `StrandAnalytics` package.

- **Sleep** belongs to the day you woke up, in your own time zone.
- **Recovery** compares a night with your own baseline. It needs four nights with heart rate variability. Nights from an imported WHOOP export count.
- **Strain** is shown on the 0–21 scale.
- An imported WHOOP score always wins over a calculated one for the same day.

Blood oxygen is not calculated: the strap sends raw sensor values and no verified conversion exists. Steps depend on the strap model.

## Storage

Readings are kept in a database in the app's private folder, separate from the main data file. **Delete local data** in the menu removes both.

## When it does not work

Open the tracker screen › **Advanced**. It shows the connection state, the newest record on the strap and the number of saved readings, and it can share a connection log. The log lists connection steps only.

## Not verified

The connection logic is tested against a simulated strap, including failed pairing, lost links, interrupted sync and failed saves. It has not been run against a physical strap from this repository.
