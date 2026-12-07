// 非官方，仅供公开 SDK 严格编译调用方。依据 DevEco Studio 的 HMS API 26 声明。
import type { WantAgent } from '@ohos.wantAgent';
declare namespace liveViewManager {
  enum CapsuleType { CAPSULE_TYPE_TEXT = 1 }
  enum LifeCycleMode { AUTO_STOP_WHEN_APP_TERMINATE = 1 }
  interface TextCapsule { type: CapsuleType; status: number; icon?: string; backgroundColor?: string; title?: string; content?: string; }
  interface RichText { text: string; }
  enum LayoutType { LAYOUT_TYPE_DEFAULT = -1 }
  interface PickupLayout { layoutType: LayoutType; }
  interface PrimaryData { title?: string; content?: Array<RichText>; keepTime?: number; clickAction?: WantAgent; layoutData?: PickupLayout; }
  interface LiveViewData { primary: PrimaryData; capsule?: TextCapsule; }
  interface LiveViewTimer { time?: number; isCountdown?: boolean; }
  interface LiveView { id: number; event: string; lifeCycleMode?: LifeCycleMode; isMute?: boolean; timer?: LiveViewTimer; liveViewData: LiveViewData; }
  interface LiveViewResult { resultCode: number; }
  function isLiveViewEnabled(): Promise<boolean>;
  function getActiveLiveView(id: number): Promise<LiveView>;
  function startLiveView(view: LiveView): Promise<LiveViewResult>;
  function updateLiveView(view: LiveView): Promise<LiveViewResult>;
  function stopLiveView(view: LiveView): Promise<LiveViewResult>;
}
export default liveViewManager;
