import EventKit
import EventKitUI
import Flutter
import UIKit

/// The phone's calendars for lib/services/calendar_service.dart: reads events to
/// import or show on the Radar, and keeps Vaulty's own calendar in step with dated items.
///
/// Vaulty's calendar goes where the user's new events go. That's "On My
/// iPhone" when iCloud Calendars is off; otherwise it syncs with that account,
/// and the app says so before turning sync on.
final class CalendarBridge: NSObject, FlutterPlugin {
  private let store = EKEventStore()

  /// Answers `openEvent` once the event's screen closes.
  private var closed: FlutterResult?

  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(name: "vaulty/calendar", binaryMessenger: registrar.messenger())
    registrar.addMethodCallDelegate(CalendarBridge(), channel: channel)
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any] ?? [:]
    do {
      switch call.method {
      case "hasAccess":
        result(hasAccess)
      case "requestAccess":
        requestAccess(result)
      case "openSettings":
        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
        result(nil)
      case "home":
        let source = home()
        result(["local": source.map { $0.sourceType == .local } ?? true, "name": source.map(name) ?? "this iPhone"])
      case "ensureCalendar":
        result(try ensureCalendar(args["id"] as? String))
      case "removeCalendar":
        if let id = args["id"] as? String, let calendar = store.calendar(withIdentifier: id) {
          try store.removeCalendar(calendar, commit: true)
        }
        result(nil)
      case "upsertEvent":
        result(try upsertEvent(args))
      case "deleteEvent":
        if let id = args["id"] as? String, let event = store.event(withIdentifier: id) {
          try store.remove(event, span: .futureEvents, commit: true)
        }
        result(nil)
      case "events":
        let from = Date(timeIntervalSince1970: (args["from"] as? Double ?? 0) / 1000)
        let to = Date(timeIntervalSince1970: (args["to"] as? Double ?? 0) / 1000)
        let exclude = args["exclude"] as? String
        let occurrences = args["occurrences"] as? Bool ?? false
        DispatchQueue.global(qos: .userInitiated).async {
          let found = self.events(from: from, to: to, excluding: exclude, occurrences: occurrences)
          DispatchQueue.main.async { result(found) }
        }
      case "openEvent":
        openEvent(args, result)
      default:
        result(FlutterMethodNotImplemented)
      }
    } catch {
      result(FlutterError(code: "CALENDAR", message: error.localizedDescription, details: nil))
    }
  }

  // MARK: Access

  private var hasAccess: Bool {
    let status = EKEventStore.authorizationStatus(for: .event)
    if #available(iOS 17.0, *) { return status == .fullAccess }
    return status == .authorized
  }

  private func requestAccess(_ result: @escaping FlutterResult) {
    let done: (Bool, Error?) -> Void = { granted, _ in
      DispatchQueue.main.async {
        // A store made before access was granted can't see any calendars yet.
        if granted { self.store.reset() }
        result(granted)
      }
    }
    if #available(iOS 17.0, *) {
      store.requestFullAccessToEvents(completion: done)
    } else {
      store.requestAccess(to: .event, completion: done)
    }
  }

  // MARK: Vaulty's calendar

  /// Where new calendars go: the account the user's own new events go to.
  private func home() -> EKSource? {
    store.defaultCalendarForNewEvents?.source
      ?? store.sources.first { $0.sourceType == .local }
      ?? store.sources.first { $0.sourceType == .calDAV }
  }

  private func name(_ source: EKSource) -> String {
    source.sourceType == .local ? "this iPhone" : source.title
  }

  /// The calendar to write to. `fresh` means it was just made, so it holds
  /// none of the events Dart remembers.
  private func ensureCalendar(_ id: String?) throws -> [String: Any] {
    if let id, let calendar = store.calendar(withIdentifier: id) {
      return ["id": calendar.calendarIdentifier, "fresh": false]
    }
    guard let source = home() else { throw BridgeError("There’s no calendar account to add to") }
    let calendar = EKCalendar(for: .event, eventStore: store)
    calendar.title = "Vaulty"
    calendar.cgColor = UIColor(red: 0x5B / 255, green: 0x44 / 255, blue: 0xF2 / 255, alpha: 1).cgColor
    calendar.source = source
    try store.saveCalendar(calendar, commit: true)
    return ["id": calendar.calendarIdentifier, "fresh": true]
  }

  /// One all-day event, repeating if the item does. No alarms: Vaulty reminds.
  private func upsertEvent(_ args: [String: Any]) throws -> String {
    guard let calendarId = args["calendarId"] as? String, let calendar = store.calendar(withIdentifier: calendarId)
    else { throw BridgeError("The Vaulty calendar is missing") }
    var day = DateComponents()
    day.year = args["year"] as? Int
    day.month = args["month"] as? Int
    day.day = args["day"] as? Int
    guard let start = Calendar.current.date(from: day) else { throw BridgeError("Bad date") }

    let event = (args["eventId"] as? String).flatMap { store.event(withIdentifier: $0) } ?? EKEvent(eventStore: store)
    event.calendar = calendar
    event.title = args["title"] as? String
    event.notes = args["notes"] as? String
    event.isAllDay = true
    event.startDate = start
    event.endDate = start
    event.alarms = nil
    // Like Vaulty, iOS moves a repeat to the month's last day when the month is
    // too short, so plain rules do. Android needs more: see CalendarBridge.kt.
    switch args["recurrence"] as? String {
    case "YEARLY": event.recurrenceRules = [EKRecurrenceRule(recurrenceWith: .yearly, interval: 1, end: nil)]
    case "HALF_YEARLY": event.recurrenceRules = [EKRecurrenceRule(recurrenceWith: .monthly, interval: 6, end: nil)]
    case "QUARTERLY": event.recurrenceRules = [EKRecurrenceRule(recurrenceWith: .monthly, interval: 3, end: nil)]
    case "MONTHLY": event.recurrenceRules = [EKRecurrenceRule(recurrenceWith: .monthly, interval: 1, end: nil)]
    case "WEEKLY": event.recurrenceRules = [EKRecurrenceRule(recurrenceWith: .weekly, interval: 1, end: nil)]
    default: event.recurrenceRules = nil
    }
    // A fetched repeating event is its first occurrence, so this covers the series.
    try store.save(event, span: .futureEvents, commit: true)
    guard let id = event.eventIdentifier else { throw BridgeError("The event wasn’t saved") }
    return id
  }

  // MARK: Reading

  /// Occurrences between [from] and [to] in other calendars, one per event.
  /// With [occurrences], every one of them, less cancelled and declined events
  /// and any Vaulty wrote from another phone or an earlier install.
  private func events(from: Date, to: Date, excluding exclude: String?, occurrences: Bool) -> [[String: Any]] {
    let calendars = store.calendars(for: .event).filter { $0.calendarIdentifier != exclude }
    if calendars.isEmpty { return [] }
    let day = DateFormatter()
    day.calendar = Calendar(identifier: .gregorian)
    day.locale = Locale(identifier: "en_US_POSIX")
    day.timeZone = .current
    day.dateFormat = "yyyy-MM-dd"
    let clock = DateFormatter()
    clock.calendar = day.calendar
    clock.locale = day.locale
    clock.timeZone = .current
    clock.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
    var seen = Set<String>()
    let predicate = store.predicateForEvents(withStart: from, end: to, calendars: calendars)
    return store.events(matching: predicate)
      .sorted { $0.startDate < $1.startDate }
      .compactMap { event in
        guard let id = event.eventIdentifier else { return nil }
        if occurrences {
          if event.status == .canceled || declined(event) || isOurs(event) { return nil }
        } else if !seen.insert(id).inserted {
          return nil
        }
        return [
          "id": id,
          "title": event.title ?? "",
          "date": day.string(from: event.startDate),
          "calendar": event.calendar?.title ?? "",
          "kind": kind(event.calendar),
          "recurrence": cadence(event),
          "allDay": event.isAllDay,
          "start": clock.string(from: event.startDate),
          "end": clock.string(from: event.endDate),
          "startMillis": millis(event.startDate),
          "endMillis": millis(event.endDate),
          "location": event.location ?? "",
        ]
      }
  }

  private func millis(_ date: Date) -> Int { Int((date.timeIntervalSince1970 * 1000).rounded()) }

  private func declined(_ event: EKEvent) -> Bool {
    event.attendees?.contains { $0.isCurrentUser && $0.participantStatus == .declined } ?? false
  }

  private func isOurs(_ event: EKEvent) -> Bool { event.notes?.hasPrefix("Added by Vaulty.") ?? false }

  /// Shows one occurrence in the system's event screen. Answers false if it's
  /// gone, or true once that screen closes, since it may have been edited.
  private func openEvent(_ args: [String: Any], _ result: @escaping FlutterResult) {
    let start = args["start"] as? Int ?? 0
    let from = Date(timeIntervalSince1970: Double(start) / 1000)
    let to = max(Date(timeIntervalSince1970: (args["end"] as? Double ?? 0) / 1000), from.addingTimeInterval(1))
    // An identifier alone finds a repeating event's first occurrence.
    let found = store.events(matching: store.predicateForEvents(withStart: from, end: to, calendars: nil))
      .first { $0.eventIdentifier == args["id"] as? String && millis($0.startDate) == start }
    guard closed == nil, let found, var top = rootViewController() else { return result(false) }
    while let presented = top.presentedViewController, !presented.isBeingDismissed { top = presented }

    let viewer = EKEventViewController()
    viewer.event = found
    viewer.allowsEditing = true
    viewer.delegate = self
    let sheet = UINavigationController(rootViewController: viewer)
    sheet.modalPresentationStyle = .pageSheet
    sheet.presentationController?.delegate = self
    closed = result
    top.present(sheet, animated: true)
  }

  private func rootViewController() -> UIViewController? {
    UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene }
      .flatMap(\.windows)
      .first(where: \.isKeyWindow)?.rootViewController
  }

  private func finishOpen() {
    let reply = closed
    closed = nil
    reply?(true)
  }

  /// Contact birthdays, and subscribed calendars (public holidays, sports
  /// fixtures), which the import list doesn't tick up front.
  private func kind(_ calendar: EKCalendar?) -> String {
    switch calendar?.type {
    case .birthday: return "birthdays"
    case .subscription: return "subscribed"
    default: return "regular"
    }
  }

  /// Yearly or monthly repeats come across; anything fancier imports as a one-off.
  private func cadence(_ event: EKEvent) -> String {
    guard let rule = event.recurrenceRules?.first, rule.interval == 1 else { return "NONE" }
    switch rule.frequency {
    case .yearly: return "YEARLY"
    case .monthly: return "MONTHLY"
    default: return "NONE"
    }
  }
}

extension CalendarBridge: EKEventViewDelegate, UIAdaptivePresentationControllerDelegate {
  func eventViewController(_ controller: EKEventViewController, didCompleteWith action: EKEventViewAction) {
    controller.dismiss(animated: true) { self.finishOpen() }
  }

  /// Swiped down rather than closed with Done.
  func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
    finishOpen()
  }
}

private struct BridgeError: LocalizedError {
  init(_ message: String) { errorDescription = message }
  let errorDescription: String?
}
