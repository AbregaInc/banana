export interface AssistantCardEventItem {
  eventKey?: string;
  title: string;
  date: string;
  weekday?: string;
  time?: string;
  isAllDay?: boolean;
  calendar?: string;
  location?: string;
  conflict?: boolean;
  hasJoinURL?: boolean;
  joinURL?: string;
}

export interface AssistantCardFreeSlot {
  date: string;
  weekday?: string;
  start: string;
  end: string;
  durationMinutes: number;
}

export interface AssistantCardTaskItem {
  id?: string;
  title: string;
  date?: string;
  due?: string;
  overdue: boolean;
  completed: boolean;
  priority?: string;
  recurring?: boolean;
}

export interface AssistantCardWorkoutItem {
  activity: string;
  date: string;
  weekday?: string;
  time?: string;
  durationMinutes: number;
  distanceKm?: number;
  energyKcal?: number;
  avgHeartRate?: number;
}

export interface AssistantCardHealthMetric {
  key: string;
  label: string;
  latest: number;
  average?: number;
  unit: string;
}

export interface AssistantCardNight {
  date: string;
  bedtime: string;
  wake: string;
  asleepHours: number;
  timesUp: number;
}

export interface AssistantCardWeatherDay {
  date: string;
  weekday: string;
  condition: string;
  symbol: string;
  highF: number;
  lowF: number;
  peakPrecipPercent: number;
  maxWindMph?: number;
  rainWindow?: string;
}

export interface AssistantCardRoutineItem {
  name: string;
  triggerKind?: string;
  schedule: string;
  durationMinutes: number;
  enabled: boolean;
  statusToday?: string;
}

export interface AssistantCardInboxThread {
  subject: string;
  sender: string;
  date: string;
  unread: boolean;
  hasAttachment: boolean;
  latestMessageIsMine?: boolean;
}

export interface AssistantCardNoteItem {
  id: string;
  text: string;
  createdAt?: string;
}

export interface AssistantCardBookingType {
  title: string;
  slug?: string;
  durationMinutes?: number;
  active?: boolean;
  url?: string;
}

export interface AssistantCardActionItem {
  id?: string;
  title: string;
  date?: string;
  start?: string;
  end?: string;
  isAllDay?: boolean;
  calendar?: string;
  location?: string;
}

export interface AssistantCardPayload {
  kind: 'events' | 'free_slots' | 'tasks' | 'workouts' | 'health' | 'weather' | 'routines' | 'inbox' | 'notes' | 'booking_link' | 'action_receipt';
  title: string;
  windowLabel?: string;
  totalCount?: number;
  returnedCount?: number;
  hasMore?: boolean;
  overlapsCount?: number;
  minimumMinutes?: number;
  openCount?: number;
  overdueCount?: number;
  completedCount?: number;
  totalWorkouts?: number;
  totalDurationMinutes?: number;
  totalDistanceKm?: number;
  totalEnergyKcal?: number;
  placeName?: string;
  enabledCount?: number;
  mailbox?: string;
  bookingURL?: string;
  bookingHandle?: string;
  bookingAvailable?: boolean;
  hasConfirmedLink?: boolean;
  canShare?: boolean;
  bookingNote?: string;
  actionKind?: string;
  actionStatus?: 'saved' | 'discarded';
  actionItems?: AssistantCardActionItem[];
  items?: AssistantCardEventItem[];
  slots?: AssistantCardFreeSlot[];
  tasks?: AssistantCardTaskItem[];
  workouts?: AssistantCardWorkoutItem[];
  metrics?: AssistantCardHealthMetric[];
  latestNight?: AssistantCardNight;
  days?: AssistantCardWeatherDay[];
  routines?: AssistantCardRoutineItem[];
  threads?: AssistantCardInboxThread[];
  notes?: AssistantCardNoteItem[];
  bookingTypes?: AssistantCardBookingType[];
}

function windowRangeLabel(start?: unknown, end?: unknown): string | undefined {
  if (typeof start !== 'string' || !start) return undefined;
  if (typeof end !== 'string' || !end || end === start) return start;
  return `${start} – ${end}`;
}

function parseMinutesClock(hhmm: unknown): number | undefined {
  if (typeof hhmm !== 'string') return undefined;
  const parts = hhmm.split(':');
  if (parts.length !== 2) return undefined;
  const h = Number(parts[0]);
  const m = Number(parts[1]);
  if (!Number.isInteger(h) || !Number.isInteger(m)) return undefined;
  return h * 60 + m;
}

function weekdayFromISO(day: unknown): string | undefined {
  if (typeof day !== 'string' || !/^\d{4}-\d{2}-\d{2}$/.test(day)) return undefined;
  const parsed = new Date(`${day}T12:00:00Z`);
  if (Number.isNaN(parsed.getTime())) return undefined;
  return ['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat'][parsed.getUTCDay()];
}

const healthMetricSpecs: ReadonlyArray<{ key: string; label: string; unit: string }> = [
  { key: 'sleepHours', label: 'Sleep', unit: 'h' },
  { key: 'restingHRBpm', label: 'Resting HR', unit: 'bpm' },
  { key: 'hrvMs', label: 'HRV', unit: 'ms' },
  { key: 'steps', label: 'Steps', unit: '' },
  { key: 'exerciseMinutes', label: 'Exercise', unit: 'min' },
  { key: 'activeEnergyKcal', label: 'Active kcal', unit: 'kcal' },
  { key: 'vo2Max', label: 'VO₂ max', unit: '' },
  { key: 'bodyMassKg', label: 'Weight', unit: 'kg' },
];

export function buildToolCard(toolName: string | undefined, rawText: string): AssistantCardPayload | undefined {
  if (!toolName || !rawText) return undefined;
  let data: any;
  try {
    data = JSON.parse(rawText);
  } catch {
    return undefined;
  }
  if (!data || typeof data !== 'object') return undefined;

  switch (toolName) {
    case 'list_calendar_events': {
      if (!Array.isArray(data.items) || data.items.length === 0) return undefined;
      const overlaps = Array.isArray(data.overlaps) ? data.overlaps : [];
      const conflictPairs = new Set<string>();
      for (const ov of overlaps) {
        if (typeof ov?.date === 'string') {
          if (typeof ov.firstTitle === 'string') conflictPairs.add(`${ov.date}|${ov.firstTitle}`);
          if (typeof ov.secondTitle === 'string') conflictPairs.add(`${ov.date}|${ov.secondTitle}`);
        }
      }
      const label = windowRangeLabel(data.window?.start, data.window?.end);
      return {
        kind: 'events',
        title: label ?? 'Calendar events',
        ...(label ? { windowLabel: label } : {}),
        totalCount: typeof data.totalCount === 'number' ? data.totalCount : data.items.length,
        hasMore: Boolean(data.hasMore),
        ...(overlaps.length > 0 ? { overlapsCount: overlaps.length } : {}),
        items: data.items.slice(0, 6).map((item: any) => {
          const date = String(item?.date ?? '');
          const title = String(item?.title ?? 'Untitled');
          const timeText =
            item?.isAllDay === true
              ? 'All day'
              : typeof item?.start === 'string' && typeof item?.end === 'string'
                ? `${item.start}–${item.end}`
                : typeof item?.time === 'string'
                  ? item.time
                  : undefined;
          const joinURL =
            typeof item?.joinURL === 'string' && /^https:\/\//i.test(item.joinURL.trim())
              ? item.joinURL.trim()
              : undefined;
          return {
            ...(typeof item?.eventKey === 'string' && item.eventKey ? { eventKey: item.eventKey } : {}),
            title,
            date,
            ...(typeof item?.weekday === 'string' ? { weekday: item.weekday } : {}),
            ...(timeText ? { time: timeText } : {}),
            ...(typeof item?.isAllDay === 'boolean' ? { isAllDay: item.isAllDay } : {}),
            ...(typeof item?.calendar === 'string' && item.calendar ? { calendar: item.calendar } : {}),
            ...(typeof item?.location === 'string' && item.location ? { location: item.location } : {}),
            ...(conflictPairs.has(`${date}|${title}`) ? { conflict: true } : {}),
            ...(typeof item?.joinURL === 'string' && item.joinURL ? { hasJoinURL: true } : {}),
            ...(joinURL ? { joinURL } : {}),
          };
        }),
      };
    }

    case 'find_free_time': {
      const rawSlots = Array.isArray(data.windows) ? data.windows : Array.isArray(data.slots) ? data.slots : [];
      if (rawSlots.length === 0) return undefined;
      const label = windowRangeLabel(data.window?.start ?? data.date, data.window?.end ?? data.through);
      return {
        kind: 'free_slots',
        title: label ? `Free time · ${label}` : 'Free time',
        ...(label ? { windowLabel: label } : {}),
        minimumMinutes: typeof data.minimumMinutes === 'number' ? data.minimumMinutes : 30,
        hasMore: Boolean(data.hasMore),
        slots: rawSlots.slice(0, 6).map((slot: any) => {
          const startMin = parseMinutesClock(slot?.start);
          const endMin = parseMinutesClock(slot?.end);
          const durationMinutes =
            typeof slot?.durationMinutes === 'number'
              ? slot.durationMinutes
              : startMin !== undefined && endMin !== undefined && endMin > startMin
                ? endMin - startMin
                : 0;
          const date = String(slot?.date ?? '');
          const weekday = typeof slot?.weekday === 'string' ? slot.weekday : weekdayFromISO(date);
          return {
            date,
            ...(weekday ? { weekday } : {}),
            start: String(slot?.start ?? ''),
            end: String(slot?.end ?? ''),
            durationMinutes,
          };
        }),
      };
    }

    case 'list_tasks': {
      if (!Array.isArray(data.tasks) || data.tasks.length === 0) return undefined;
      return {
        kind: 'tasks',
        title: 'Reminders',
        openCount: typeof data.openCount === 'number' ? data.openCount : 0,
        overdueCount: typeof data.overdueCount === 'number' ? data.overdueCount : 0,
        completedCount: typeof data.completedCount === 'number' ? data.completedCount : 0,
        totalCount: typeof data.totalCount === 'number' ? data.totalCount : data.tasks.length,
        hasMore: Boolean(data.hasMore),
        tasks: data.tasks.slice(0, 6).map((task: any) => {
          const datePart = typeof task?.date === 'string' ? task.date : undefined;
          const timePart = typeof task?.time === 'string' ? task.time : undefined;
          const due = datePart ? (timePart ? `${datePart} · ${timePart}` : datePart) : undefined;
          return {
            ...(typeof task?.id === 'string' && task.id ? { id: task.id } : {}),
            title: String(task?.title ?? 'Reminder'),
            ...(datePart ? { date: datePart } : {}),
            ...(due ? { due } : {}),
            overdue: Boolean(task?.overdue),
            completed: Boolean(task?.completed),
            ...(typeof task?.priority === 'string' ? { priority: task.priority } : {}),
            ...(task?.recurring === true ? { recurring: true } : {}),
          };
        }),
      };
    }

    case 'read_workouts': {
      const workouts = Array.isArray(data.workouts) ? data.workouts : [];
      const totalWorkouts = typeof data.totals?.totalWorkouts === 'number' ? data.totals.totalWorkouts : workouts.length;
      if (workouts.length === 0 && totalWorkouts === 0) return undefined;
      const label = windowRangeLabel(data.window?.start, data.window?.end);
      return {
        kind: 'workouts',
        title: typeof data.activity === 'string' && data.activity ? `Workouts · ${data.activity}` : 'Workouts',
        ...(label ? { windowLabel: label } : {}),
        totalWorkouts,
        totalDurationMinutes: typeof data.totals?.totalDurationMinutes === 'number' ? data.totals.totalDurationMinutes : 0,
        ...(typeof data.totals?.totalDistanceKm === 'number' ? { totalDistanceKm: data.totals.totalDistanceKm } : {}),
        ...(typeof data.totals?.totalEnergyKcal === 'number' ? { totalEnergyKcal: data.totals.totalEnergyKcal } : {}),
        hasMore: Boolean(data.hasMore),
        workouts: workouts.slice(0, 5).map((w: any) => ({
          activity: String(w?.activity ?? 'Workout'),
          date: String(w?.date ?? ''),
          ...(typeof w?.weekday === 'string' ? { weekday: w.weekday } : {}),
          ...(typeof w?.time === 'string' ? { time: w.time } : {}),
          durationMinutes: typeof w?.durationMinutes === 'number' ? w.durationMinutes : 0,
          ...(typeof w?.distanceKm === 'number' ? { distanceKm: w.distanceKm } : {}),
          ...(typeof w?.energyKcal === 'number' ? { energyKcal: w.energyKcal } : {}),
          ...(typeof w?.avgHeartRate === 'number' ? { avgHeartRate: w.avgHeartRate } : {}),
        })),
      };
    }

    case 'read_sleep_health': {
      const metricsObj = data.metrics && typeof data.metrics === 'object' ? data.metrics : {};
      const metrics: AssistantCardHealthMetric[] = [];
      for (const spec of healthMetricSpecs) {
        const entry = metricsObj[spec.key];
        if (entry && typeof entry.latest === 'number') {
          metrics.push({
            key: spec.key,
            label: spec.label,
            latest: entry.latest,
            ...(typeof entry.average === 'number' ? { average: entry.average } : {}),
            unit: spec.unit,
          });
        }
        if (metrics.length >= 5) break;
      }
      const nights = Array.isArray(data.nights) ? data.nights : [];
      const firstNight = nights[0];
      const latestNight: AssistantCardNight | undefined =
        firstNight && typeof firstNight.date === 'string' && typeof firstNight.asleepHours === 'number'
          ? {
              date: firstNight.date,
              bedtime: String(firstNight.bedtime ?? ''),
              wake: String(firstNight.wake ?? ''),
              asleepHours: firstNight.asleepHours,
              timesUp: typeof firstNight.timesUp === 'number' ? firstNight.timesUp : 0,
            }
          : undefined;
      if (metrics.length === 0 && !latestNight) return undefined;
      const label = windowRangeLabel(data.window?.start, data.window?.end);
      return {
        kind: 'health',
        title: 'Sleep & health',
        ...(label ? { windowLabel: label } : {}),
        metrics,
        ...(latestNight ? { latestNight } : {}),
      };
    }

    case 'read_weather': {
      if (!Array.isArray(data.days) || data.days.length === 0) return undefined;
      const placeName = typeof data.placeName === 'string' && data.placeName ? data.placeName : undefined;
      return {
        kind: 'weather',
        title: placeName ? `Weather · ${placeName}` : 'Weather',
        ...(placeName ? { placeName } : {}),
        days: data.days.slice(0, 7).map((d: any) => ({
          date: String(d?.date ?? ''),
          weekday: String(d?.weekday ?? ''),
          condition: String(d?.condition ?? ''),
          symbol: String(d?.symbol ?? 'cloud.sun.fill'),
          highF: typeof d?.highF === 'number' ? d.highF : 0,
          lowF: typeof d?.lowF === 'number' ? d.lowF : 0,
          peakPrecipPercent: typeof d?.peakPrecipPercent === 'number' ? d.peakPrecipPercent : 0,
          ...(typeof d?.maxWindMph === 'number' ? { maxWindMph: d.maxWindMph } : {}),
          ...(typeof d?.rainWindow === 'string' && d.rainWindow ? { rainWindow: d.rainWindow } : {}),
        })),
      };
    }

    case 'read_routines': {
      if (!Array.isArray(data.routines) || data.routines.length === 0) return undefined;
      return {
        kind: 'routines',
        title: 'Routines',
        enabledCount: typeof data.enabledCount === 'number' ? data.enabledCount : 0,
        totalCount: typeof data.totalCount === 'number' ? data.totalCount : data.routines.length,
        routines: data.routines.slice(0, 6).map((r: any) => ({
          name: String(r?.name ?? 'Routine'),
          ...(typeof r?.triggerKind === 'string' ? { triggerKind: r.triggerKind } : {}),
          schedule: String(r?.schedule ?? ''),
          durationMinutes: typeof r?.durationMinutes === 'number' ? r.durationMinutes : 0,
          enabled: Boolean(r?.enabled),
          ...(typeof r?.statusToday === 'string' && r.statusToday ? { statusToday: r.statusToday } : {}),
        })),
      };
    }

    case 'read_mail_inbox': {
      if (!Array.isArray(data.threads) || data.threads.length === 0) return undefined;
      const mailbox = typeof data.mailbox === 'string' && data.mailbox ? data.mailbox : 'inbox';
      const label = mailbox.charAt(0).toUpperCase() + mailbox.slice(1);
      return {
        kind: 'inbox',
        title: label,
        mailbox,
        returnedCount: typeof data.returnedCount === 'number' ? data.returnedCount : data.threads.length,
        hasMore: Boolean(data.hasMore),
        threads: data.threads.slice(0, 5).map((t: any) => ({
          subject: String(t?.subject ?? '(No subject)'),
          sender: String(t?.sender ?? ''),
          date: typeof t?.date === 'string' ? t.date.slice(0, 10) : '',
          unread: Boolean(t?.unread),
          hasAttachment: Boolean(t?.hasAttachment),
          ...(typeof t?.latestMessageIsMine === 'boolean' ? { latestMessageIsMine: t.latestMessageIsMine } : {}),
        })),
      };
    }

    case 'list_notes': {
      if (!Array.isArray(data.notes) || data.notes.length === 0) return undefined;
      const notes = data.notes
        .slice(0, 5)
        .map((n: any) => {
          const baseText = String(n?.text ?? '').trim();
          const header = typeof n?.eventTitle === 'string' && n.eventTitle.trim() ? n.eventTitle.trim() : '';
          const userPreview = typeof n?.userNotesPreview === 'string' && n.userNotesPreview.trim() ? n.userNotesPreview.trim() : '';
          const text = baseText || userPreview || header;
          return {
            id: String(n?.id ?? ''),
            text: header && baseText && !baseText.toLowerCase().startsWith(header.toLowerCase()) ? `${header}: ${baseText}` : text,
            ...(typeof n?.createdAt === 'string' && n.createdAt ? { createdAt: n.createdAt.slice(0, 10) } : {}),
          };
        })
        .filter((n: AssistantCardNoteItem) => n.id.length > 0 && n.text.length > 0);
      if (notes.length === 0) return undefined;
      return {
        kind: 'notes',
        title: 'Notes',
        totalCount: typeof data.totalCount === 'number' ? data.totalCount : data.notes.length,
        hasMore: Boolean(data.hasMore),
        notes,
      };
    }

    case 'read_booking_link': {
      const bookingURL = typeof data.bookingURL === 'string' && data.bookingURL ? data.bookingURL : undefined;
      const bookingHandle = typeof data.handle === 'string' && data.handle ? data.handle : undefined;
      const bookingNote = typeof data.note === 'string' && data.note ? data.note : undefined;
      const types: AssistantCardBookingType[] = Array.isArray(data.bookingTypes)
        ? data.bookingTypes
            .filter((t: any) => t && typeof t.title === 'string' && t.title.trim())
            .map((t: any) => ({
              title: String(t.title),
              ...(typeof t.slug === 'string' && t.slug ? { slug: t.slug } : {}),
              ...(typeof t.durationMinutes === 'number' ? { durationMinutes: t.durationMinutes } : {}),
              ...(typeof t.active === 'boolean' ? { active: t.active } : {}),
              ...(typeof t.url === 'string' && t.url ? { url: t.url } : {}),
            }))
        : [];
      return {
        kind: 'booking_link',
        title: 'Booking link',
        ...(bookingURL ? { bookingURL } : {}),
        ...(bookingHandle ? { bookingHandle } : {}),
        ...(typeof data.available === 'boolean' ? { bookingAvailable: data.available } : {}),
        ...(typeof data.hasConfirmedLink === 'boolean' ? { hasConfirmedLink: data.hasConfirmedLink } : {}),
        ...(typeof data.canShare === 'boolean' ? { canShare: data.canShare } : {}),
        ...(bookingNote ? { bookingNote } : {}),
        ...(types.length ? { bookingTypes: types } : {}),
      };
    }

    default:
      return undefined;
  }
}

export function buildActionReceiptCard(
  actions: ReadonlyArray<Record<string, any>>,
  savedIds: ReadonlySet<string>,
): AssistantCardPayload | undefined {
  const eligible = actions.filter((a) => a && typeof a.kind === 'string' && a.kind !== 'search' && a.kind !== 'navigation');
  if (eligible.length === 0) return undefined;
  const distinctKinds = [...new Set(eligible.map((a) => String(a.kind)))];
  const primaryKind = distinctKinds.length === 1 ? distinctKinds[0] : 'mixed';
  const savedCount = eligible.filter((a) => a.saved === true || (typeof a.id === 'string' && savedIds.has(a.id))).length;
  const status: 'saved' | 'discarded' = savedCount > 0 ? 'saved' : 'discarded';
  const count = savedCount > 0 ? savedCount : eligible.length;
  const singularPlural = (n: number, s: string, p: string) => (n === 1 ? `1 ${s}` : `${n} ${p}`);
  let title: string;
  if (primaryKind === 'mixed') {
    title = status === 'saved'
      ? `${singularPlural(count, 'change', 'changes')} applied`
      : `${singularPlural(count, 'change', 'changes')} prepared`;
  } else if (status === 'saved') {
    switch (primaryKind) {
      case 'event': title = `${singularPlural(count, 'event', 'events')} added`; break;
      case 'eventCancel': title = `${singularPlural(count, 'event', 'events')} cancelled`; break;
      case 'eventUpdate': title = `${singularPlural(count, 'event', 'events')} updated`; break;
      case 'eventRsvp': title = `${singularPlural(count, 'RSVP', 'RSVPs')} sent`; break;
      case 'task': title = `${singularPlural(count, 'reminder', 'reminders')} saved`; break;
      case 'note': title = `${singularPlural(count, 'note', 'notes')} saved`; break;
      case 'meal': title = `${singularPlural(count, 'meal', 'meals')} saved`; break;
      case 'mailDraft': title = `${singularPlural(count, 'email draft', 'email drafts')} saved`; break;
      case 'mailTriage': title = `${singularPlural(count, 'email action', 'email actions')} applied`; break;
      default: title = `${count} saved`; break;
    }
  } else {
    switch (primaryKind) {
      case 'event': title = `${singularPlural(count, 'event', 'events')} prepared`; break;
      case 'eventCancel': title = `${singularPlural(count, 'cancellation', 'cancellations')} prepared`; break;
      case 'eventUpdate': title = `${singularPlural(count, 'event update', 'event updates')} prepared`; break;
      case 'eventRsvp': title = `${singularPlural(count, 'RSVP', 'RSVPs')} prepared`; break;
      case 'task': title = `${singularPlural(count, 'reminder', 'reminders')} prepared`; break;
      case 'note': title = `${singularPlural(count, 'note', 'notes')} prepared`; break;
      case 'meal': title = `${singularPlural(count, 'meal', 'meals')} prepared`; break;
      case 'mailDraft': title = `${singularPlural(count, 'email draft', 'email drafts')} prepared`; break;
      case 'mailTriage': title = `${singularPlural(count, 'email action', 'email actions')} prepared`; break;
      default: title = `${count} prepared`; break;
    }
  }
  const uniqueTitles = [...new Set(eligible.map((a) => (typeof a.title === 'string' ? a.title.trim() : '')).filter(Boolean))];
  const days = [...new Set(eligible.map((a) => (typeof a.day === 'string' ? a.day.trim() : '')).filter(Boolean))].sort();
  const labelParts: string[] = [];
  if (primaryKind === 'mixed') {
    const breakdown: string[] = [];
    for (const k of distinctKinds) {
      const n = eligible.filter((a) => a.kind === k).length;
      switch (k) {
        case 'event': breakdown.push(singularPlural(n, 'new event', 'new events')); break;
        case 'eventCancel': breakdown.push(singularPlural(n, 'cancellation', 'cancellations')); break;
        case 'eventUpdate': breakdown.push(singularPlural(n, 'update', 'updates')); break;
        case 'eventRsvp': breakdown.push(singularPlural(n, 'RSVP', 'RSVPs')); break;
        default: breakdown.push(`${n} ${k}`); break;
      }
    }
    labelParts.push(breakdown.join(' · '));
  } else if (uniqueTitles.length === 1) {
    labelParts.push(uniqueTitles[0]);
  }
  if (days.length === 1) labelParts.push(days[0]);
  else if (days.length > 1) labelParts.push(`${days[0]} – ${days[days.length - 1]}`);
  const actionItems: AssistantCardActionItem[] = eligible.map((a) => ({
    ...(typeof a.id === 'string' && a.id ? { id: a.id } : {}),
    title: typeof a.title === 'string' && a.title.trim() ? a.title.trim() : String(a.kind),
    ...(typeof a.day === 'string' && a.day ? { date: a.day } : {}),
    ...(typeof a.start === 'string' && a.start ? { start: a.start } : {}),
    ...(typeof a.end === 'string' && a.end ? { end: a.end } : {}),
    ...(typeof a.isAllDay === 'boolean' ? { isAllDay: a.isAllDay } : {}),
    ...(typeof a.calendarTitle === 'string' && a.calendarTitle ? { calendar: a.calendarTitle } : {}),
    ...(typeof a.location === 'string' && a.location ? { location: a.location } : {}),
  }));
  return {
    kind: 'action_receipt',
    title,
    ...(labelParts.length ? { windowLabel: labelParts.join(' · ') } : {}),
    totalCount: eligible.length,
    actionKind: primaryKind,
    actionStatus: status,
    actionItems,
  };
}
