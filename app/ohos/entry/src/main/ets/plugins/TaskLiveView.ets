import { liveViewManager } from '@kit.LiveViewKit';
import { BusinessError } from '@ohos.base';
import { WantAgent } from '@ohos.app.ability.wantAgent';

// One card follows the selected task across running, waiting and session changes.
const ID = 0x445348;
const ABSENT = 1003500009;
const ENDED = 1003500010;
const DISABLED = 1003500004;
const NO_RIGHT = 1003500005;

export interface TaskCard {
  title: string;
  step: string;
  chip: string;
  since?: number;
  open: WantAgent;
}

// HarmonyOS 7 requires primary.layoutData even for a text-only fixed area.
function taskLayout(): liveViewManager.PickupLayout {
  return { layoutType: liveViewManager.LayoutType.LAYOUT_TYPE_DEFAULT };
}

export class TaskLiveView {
  // Only an actual PROGRESS start can tell us whether the bundle has the right.
  // Recheck on the next task update so a changed grant can take effect.
  private deniedRight: boolean = false;

  supported(): boolean { return canIUse('SystemCapability.LiveView.LiveViewService'); }

  async allowed(): Promise<boolean> {
    return this.supported() && !this.deniedRight && await liveViewManager.isLiveViewEnabled();
  }

  private async exists(): Promise<boolean> {
    try {
      await liveViewManager.getActiveLiveView(ID);
      return true;
    } catch (error) {
      if ((error as BusinessError).code === ABSENT) return false;
      throw error as Error;
    }
  }

  async clear(): Promise<void> {
    if (!this.supported() || !await this.exists()) return;
    // getActiveLiveView's sequence can be the unsigned sentinel 4294967295.
    // This single serialized producer never sends a sequence, including for stop.
    const stop: liveViewManager.LiveView = { id: ID, event: 'PROGRESS', liveViewData: { primary: { keepTime: 0, layoutData: taskLayout() } } };
    try {
      const result = await liveViewManager.stopLiveView(stop);
      if (result.resultCode !== 0) throw new Error('live_view_stop_failed');
    } catch (error) {
      const code = (error as BusinessError).code;
      if (code !== ABSENT && code !== ENDED) throw error as Error;
    }
  }

  // False selects the ordinary progress notification on systems without the
  // service, with the app switch off, or without the PROGRESS scenario right.
  async show(task: TaskCard): Promise<boolean> {
    if (!this.supported() || !await liveViewManager.isLiveViewEnabled()) return false;
    const timed = task.since !== undefined && task.since > 0;
    const content = task.step.slice(0, 960) + (timed ? ' · ${placeholder.timer}' : '');
    const capsule: liveViewManager.TextCapsule = { type: liveViewManager.CapsuleType.CAPSULE_TYPE_TEXT,
      status: 1, icon: 'task_live_icon.png', backgroundColor: '#FF26364C', title: 'DSH', content: task.chip.slice(0, 127) };
    const view: liveViewManager.LiveView = { id: ID, event: 'PROGRESS', isMute: true,
      lifeCycleMode: liveViewManager.LifeCycleMode.AUTO_STOP_WHEN_APP_TERMINATE,
      liveViewData: { primary: { title: task.title.slice(0, 1023), content: [{ text: content }],
        clickAction: task.open, keepTime: 0, layoutData: taskLayout() }, capsule: capsule } };
    if (timed) view.timer = { time: Math.max(0, Date.now() - (task.since as number)), isCountdown: false };
    try {
      const result = await this.exists() ? await liveViewManager.updateLiveView(view) : await liveViewManager.startLiveView(view);
      if (result.resultCode !== 0) throw new Error('live_view_publish_failed');
      this.deniedRight = false;
      return true;
    } catch (error) {
      const code = (error as BusinessError).code;
      if (code !== DISABLED && code !== NO_RIGHT) throw error as Error;
      this.deniedRight = code === NO_RIGHT;
      return false;
    }
  }
}
