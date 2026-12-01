import assert from 'node:assert/strict';
import test from 'node:test';
import { buildToolCard } from './cards.ts';

test('buildToolCard formats and caps all nine native inline card kinds cleanly', () => {
  // 1. list_calendar_events marks conflicts, validates HTTPS joinURL, and caps at 6 rows.
  const eventsCard = buildToolCard(
    'list_calendar_events',
    JSON.stringify({
      window: { start: '2026-12-03', end: '2026-12-04' },
      totalCount: 8,
      hasMore: true,
      overlaps: [{ firstTitle: 'Standup', secondTitle: 'Dentist', date: '2026-12-03' }],
      items: Array.from({ length: 8 }, (_, idx) => ({
        title: idx === 0 ? 'Standup' : idx === 1 ? 'Dentist' : `Meeting ${idx}`,
        date: '2026-12-03',
        weekday: 'Thu',
        start: '09:00',
        end: '09:30',
        calendar: 'Work',
        joinURL: idx === 0 ? 'https://meet.example.com/1' : idx === 1 ? 'javascript:alert(1)' : undefined,
      })),
    }),
  );
  assert.equal(eventsCard?.kind, 'events');
  assert.equal(eventsCard?.items?.length, 6);
  assert.equal(eventsCard?.items?.[0].conflict, true);
  assert.equal(eventsCard?.items?.[0].hasJoinURL, true);
  assert.equal(eventsCard?.items?.[0].joinURL, 'https://meet.example.com/1');
  assert.equal(eventsCard?.items?.[1].joinURL, undefined);
  assert.equal(eventsCard?.overlapsCount, 1);

  // 2. find_free_time accepts production windows array and calculates durationMinutes.
  const freeCard = buildToolCard(
    'find_free_time',
    JSON.stringify({
      date: '2026-12-03',
      through: '2026-12-03',
      minimumMinutes: 45,
      hasMore: false,
      windows: [{ date: '2026-12-03', start: '13:00', end: '15:15' }],
    }),
  );
  assert.equal(freeCard?.kind, 'free_slots');
  assert.equal(freeCard?.slots?.[0].durationMinutes, 135);
  assert.equal(freeCard?.slots?.[0].weekday, 'Thu');

  // 3. list_tasks
  const tasksCard = buildToolCard(
    'list_tasks',
    JSON.stringify({
      openCount: 3,
      overdueCount: 1,
      completedCount: 1,
      totalCount: 4,
      hasMore: false,
      tasks: [{ title: 'Submit lab forms', date: '2026-12-01', time: '5:00 PM', overdue: true, completed: false, priority: 'high' }],
    }),
  );
  assert.equal(tasksCard?.kind, 'tasks');
  assert.equal(tasksCard?.overdueCount, 1);
  assert.equal(tasksCard?.tasks?.[0].due, '2026-12-01 · 5:00 PM');

  // 4. read_workouts
  const workoutsCard = buildToolCard(
    'read_workouts',
    JSON.stringify({
      window: { start: '2026-11-29', end: '2026-12-02' },
      totals: { totalWorkouts: 2, totalDurationMinutes: 90, totalDistanceKm: 13.0, totalEnergyKcal: 850 },
      workouts: Array.from({ length: 7 }, (_, i) => ({ activity: `Run ${i}`, date: '2026-12-02', durationMinutes: 30 })),
      hasMore: true,
    }),
  );
  assert.equal(workoutsCard?.kind, 'workouts');
  assert.equal(workoutsCard?.workouts?.length, 5);
  assert.equal(workoutsCard?.totalWorkouts, 2);

  // 5. read_sleep_health
  const healthCard = buildToolCard(
    'read_sleep_health',
    JSON.stringify({
      window: { start: '2026-11-26', end: '2026-12-02' },
      metrics: {
        sleepHours: { latest: 7.4, average: 7.1 },
        hrvMs: { latest: 68, average: 64 },
      },
      nights: [{ date: '2026-12-01', bedtime: '23:10', wake: '06:45', asleepHours: 7.2, timesUp: 1 }],
    }),
  );
  assert.equal(healthCard?.kind, 'health');
  assert.equal(healthCard?.metrics?.length, 2);
  assert.equal(healthCard?.latestNight?.asleepHours, 7.2);

  // 6. read_weather
  const weatherCard = buildToolCard(
    'read_weather',
    JSON.stringify({
      placeName: 'Harbor Point',
      days: [{ date: '2026-12-02', weekday: 'Wednesday', condition: 'Rain', symbol: 'cloud.rain.fill', highF: 52, lowF: 38, peakPrecipPercent: 65, rainWindow: '12:00 PM–4:00 PM' }],
    }),
  );
  assert.equal(weatherCard?.kind, 'weather');
  assert.equal(weatherCard?.placeName, 'Harbor Point');
  assert.equal(weatherCard?.days?.[0].peakPrecipPercent, 65);

  // 7. read_routines
  const routinesCard = buildToolCard(
    'read_routines',
    JSON.stringify({
      enabledCount: 1,
      totalCount: 2,
      routines: [{ name: 'Morning stretch', schedule: '07:00 daily', durationMinutes: 15, enabled: true, statusToday: 'Ready' }],
    }),
  );
  assert.equal(routinesCard?.kind, 'routines');
  assert.equal(routinesCard?.enabledCount, 1);

  // 8. read_mail_inbox preserves latestMessageIsMine
  const inboxCard = buildToolCard(
    'read_mail_inbox',
    JSON.stringify({
      mailbox: 'sent',
      returnedCount: 2,
      hasMore: false,
      threads: [{ subject: 'Invoice #104', sender: 'Noor Haddad', date: '2026-12-02T10:00:00Z', unread: false, hasAttachment: true, latestMessageIsMine: true }],
    }),
  );
  assert.equal(inboxCard?.kind, 'inbox');
  assert.equal(inboxCard?.threads?.[0].date, '2026-12-02');
  assert.equal(inboxCard?.threads?.[0].latestMessageIsMine, true);

  // 9. list_notes caps at 5 notes and formats createdAt date
  const notesCard = buildToolCard(
    'list_notes',
    JSON.stringify({
      totalCount: 6,
      hasMore: true,
      notes: Array.from({ length: 6 }, (_, i) => ({
        id: `n-${i + 1}`,
        text: `Checklist item ${i + 1}`,
        createdAt: '2026-11-29T09:15:00Z',
      })),
    }),
  );
  assert.equal(notesCard?.kind, 'notes');
  assert.equal(notesCard?.totalCount, 6);
  assert.equal(notesCard?.hasMore, true);
  assert.equal(notesCard?.notes?.length, 5);
  assert.equal(notesCard?.notes?.[0].id, 'n-1');
  assert.equal(notesCard?.notes?.[0].createdAt, '2026-11-29');

  // 10. read_booking_link builds booking_link card
  const bookingCard = buildToolCard(
    'read_booking_link',
    JSON.stringify({
      available: true,
      hasConfirmedLink: true,
      canShare: true,
      handle: 'noor',
      bookingURL: 'https://book.bananatheapp.com/noor',
      bookingTypes: [
        { title: '30-minute chat', slug: '30m', durationMinutes: 30, active: true, url: 'https://book.bananatheapp.com/noor/30m' },
      ],
    }),
  );
  assert.equal(bookingCard?.kind, 'booking_link');
  assert.equal(bookingCard?.title, 'Booking link');
  assert.equal(bookingCard?.bookingURL, 'https://book.bananatheapp.com/noor');
  assert.equal(bookingCard?.bookingHandle, 'noor');
  assert.equal(bookingCard?.hasConfirmedLink, true);
  assert.equal(bookingCard?.canShare, true);
  assert.equal(bookingCard?.bookingTypes?.length, 1);
  assert.equal(bookingCard?.bookingTypes?.[0].durationMinutes, 30);
});

test('buildToolCard omits empty results and malformed payloads cleanly', () => {
  assert.equal(buildToolCard('list_calendar_events', '{"items":[]}'), undefined);
  assert.equal(buildToolCard('find_free_time', '{"windows":[]}'), undefined);
  assert.equal(buildToolCard('list_tasks', '{"tasks":[]}'), undefined);
  assert.equal(buildToolCard('read_workouts', '{"totals":{"totalWorkouts":0},"workouts":[]}'), undefined);
  assert.equal(buildToolCard('read_sleep_health', '{"metrics":{},"nights":[]}'), undefined);
  assert.equal(buildToolCard('read_weather', '{"days":[]}'), undefined);
  assert.equal(buildToolCard('read_routines', '{"routines":[]}'), undefined);
  assert.equal(buildToolCard('read_mail_inbox', '{"threads":[]}'), undefined);
  assert.equal(buildToolCard('list_notes', '{"notes":[]}'), undefined);
  assert.equal(buildToolCard('read_weather', 'not-json{'), undefined);
  assert.equal(buildToolCard('day_plan', '{"items":[]}'), undefined);
});
