// 非官方，只为检查调用方逻辑。无 HMS 实现。
import UIAbility from '@ohos.app.ability.UIAbility';
declare namespace pushService {
  function getToken(): Promise<string>;
  function deleteToken(): Promise<void>;
  function on(type: 'tokenUpdate', ability: UIAbility, callback: (token: string) => void): void;
  function off(type: 'tokenUpdate', callback: (token: string) => void): void;
}
export default pushService;
