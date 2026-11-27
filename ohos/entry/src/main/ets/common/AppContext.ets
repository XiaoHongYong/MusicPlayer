import { common } from '@kit.AbilityKit';

/**
 * 全局保存 UIAbilityContext，供数据库、文件选择器、后台任务等模块使用。
 */
export class AppContext {
  private static abilityContext: common.UIAbilityContext | null = null;

  static set(context: common.UIAbilityContext): void {
    AppContext.abilityContext = context;
  }

  static get(): common.UIAbilityContext {
    if (AppContext.abilityContext === null) {
      throw new Error('AppContext has not been initialized');
    }
    return AppContext.abilityContext;
  }

  static has(): boolean {
    return AppContext.abilityContext !== null;
  }
}
