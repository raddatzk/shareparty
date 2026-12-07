import Foundation

/// Rules for turning the server or the internet path off automatically after a chosen time, so neither
/// is left on by accident (CONCEPT.md "Automatic off"). Pure, so the app's controller only schedules.
public enum AutoOff {
    /// The durations offered in Settings, in minutes; 0 means never.
    public static let choices: [Int] = [0, 15, 30, 60, 120, 240, 480]

    /// When something switched on `now` turns off again, or nil for "never".
    public static func deadline(minutes: Int, from now: Date) -> Date? {
        minutes > 0 ? now.addingTimeInterval(TimeInterval(minutes) * 60) : nil
    }

    /// Applies a persisted wish at launch: a deadline that passed while the app was not running drops
    /// the wish, a pending one is kept, and a wish without a deadline (from before a duration was
    /// chosen) gets a fresh one.
    public static func resume(wanted: Bool, offAt: Date?, minutes: Int, now: Date) -> (wanted: Bool, offAt: Date?) {
        guard wanted else { return (false, nil) }
        if let offAt {
            return offAt <= now ? (false, nil) : (true, offAt)
        }
        return (true, deadline(minutes: minutes, from: now))
    }

    /// The Settings label for a choice.
    public static func label(minutes: Int) -> String {
        guard minutes > 0 else { return "Never" }
        if minutes % 60 == 0 {
            let hours = minutes / 60
            return hours == 1 ? "After 1 hour" : "After \(hours) hours"
        }
        return "After \(minutes) minutes"
    }
}
