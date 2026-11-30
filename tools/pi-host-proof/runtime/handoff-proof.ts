import { BACKGROUND_CONTEXT as context } from '@earendil-works/chord/context';
import { createModels } from '@earendil-works/pi-ai/models';
import { Harness, ReadOnlySession, createRegistry, defineExtension, type SettledTask, type TaskRecord } from '@earendil-works/pi-durable';
import { SqliteStorage } from '@earendil-works/pi-durable/storage/sqlite';
import { ApplePiSession } from './apple-session.ts';
import { NativeDatabase } from './database.ts';
import { createLifecycleSleeper } from './lifecycle-proof.ts';

function assert(value: unknown, message: string): asserts value {
  if (!value) throw new Error(message);
}

const resources = () => (JSON.parse(nativeHostResources()) as { value: { databases: number; timers: number; modelRequests: number } }).value;

export async function runHandoffProof() {
  let armCalls = 0;
  let deliverCalls = 0;
  let wakeCalls = 0;
  const Sleeper = createLifecycleSleeper(
    () => armCalls++,
    () => deliverCalls++,
  );
  const registry = createRegistry();
  registry.install(defineExtension({ name: 'banana-handoff-proof', tasks: [Sleeper] }));
  const options = { models: createModels(), registry };
  const viewer = nativeMode === 'handoff-viewer' || nativeMode === 'handoff-completed';
  const session = viewer ? undefined : new ApplePiSession(options);
  const harness = viewer
    ? await Harness.open(await SqliteStorage.open(new NativeDatabase()), { ...options, readOnly: true, onWake: () => wakeCalls++ }, context)
    : await session!.activate();
  const close = () => (viewer ? harness.close(context) : session!.deactivate());
  try {
    const root = await harness.root(context);
    const tasks = await root.commit((tx) => tx.scanTasks({ kind: Sleeper.definition.name }, 10), context);
    let task: TaskRecord<{ until: number }, { phase: string }, { wokeAt: number }>;
    if (nativeMode === 'handoff-first') {
      assert(tasks.items.length === 0, 'Handoff source must start empty');
      const id = await root.commit((tx) => tx.createTask(Sleeper, { until: Date.now() + 10000 }, { ownership: { kind: 'conversation' } }), context);
      task = await new Promise<typeof task>((resolve, reject) => {
        let stop: { detach(): void } | undefined;
        const inspect = () =>
          harness.getTask(id, context).then(
            (record) => {
              if (record?.state.status === 'sleeping') {
                stop?.detach();
                resolve(record as typeof task);
              }
            },
            (error) => {
              stop?.detach();
              reject(error);
            },
          );
        stop = harness.observeCommits({
          advance: () => {
            void inspect();
          },
          end: () => {},
        });
        void inspect();
      });
      assert(armCalls === 1 && deliverCalls === 0, 'Source must close before delivery');
    } else {
      assert(tasks.items.length === 1, 'Transferred database must contain exactly one sleeper');
      task = tasks.items[0] as unknown as typeof task;
      if (viewer) {
        const expected = nativeMode === 'handoff-viewer' ? 'sleeping' : 'terminal';
        assert(task.state.status === expected, `Viewer expected ${expected}`);
        const before = JSON.stringify(task);
        let resumeRejected = false;
        let writeRejected = false;
        try {
          harness.resume();
        } catch (error) {
          resumeRejected = error instanceof ReadOnlySession;
        }
        try {
          await root.commit((tx) => tx.createTask(Sleeper, { until: Date.now() }, { ownership: { kind: 'conversation' } }), context);
        } catch (error) {
          writeRejected = error instanceof ReadOnlySession;
        }
        assert(resumeRejected && writeRejected, 'Read-only viewer must reject scheduling and writes');
        assert(JSON.stringify(await harness.getTask(task.id, context)) === before, 'Viewer must preserve the task record');
        assert(armCalls === 0 && deliverCalls === 0 && wakeCalls === 0 && !harness.wake().active, 'Viewer must execute no work');
      } else {
        const completed = (await harness.waitForTask(task.id, context)) as unknown as SettledTask<{ wokeAt: number }> & { input: { until: number } };
        assert(completed.state.outcome.status === 'completed', 'Destination must complete the transferred task');
        assert(armCalls === 0 && deliverCalls === 1, 'Destination must resume only delivery');
        assert(completed.state.outcome.result.wokeAt >= completed.input.until, 'Cross-device delivery cannot precede the epoch deadline');
        task = completed as unknown as typeof task;
      }
    }
    await close();
    const nativeResources = resources();
    assert(nativeResources.databases === 0 && nativeResources.timers === 0 && nativeResources.modelRequests === 0, 'Source/destination must release all Pi native resources before transfer');
    return { mode: nativeMode, passed: true, task, armCalls, deliverCalls, wakeCalls, readOnly: viewer, nativeResources, clock: 'real epoch clock on each host' };
  } finally {
    await close();
  }
}
