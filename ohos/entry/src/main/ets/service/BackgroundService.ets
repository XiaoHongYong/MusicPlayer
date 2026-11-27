import { common, wantAgent, WantAgent } from '@kit.AbilityKit';
import { backgroundTaskManager } from '@kit.BackgroundTasksKit';
import { Logger } from '../common/Logger';

const TAG = 'BackgroundService';

/**
 * 音频后台长任务。开始播放时启动，退出应用时停止。
 */
export class BackgroundService {
  private static running: boolean = false;

  static async start(context: common.UIAbilityContext): Promise<void> {
    if (BackgroundService.running) {
      return;
    }
    try {
      const info: wantAgent.WantAgentInfo = {
        wants: [
          {
            bundleName: context.abilityInfo.bundleName,
            abilityName: context.abilityInfo.name
          }
        ],
        operationType: wantAgent.OperationType.START_ABILITY,
        requestCode: 100,
        wantAgentFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG]
      };
      const agent: WantAgent = await wantAgent.getWantAgent(info);
      await backgroundTaskManager.startBackgroundRunning(
        context, backgroundTaskManager.BackgroundMode.AUDIO_PLAYBACK, agent);
      BackgroundService.running = true;
      Logger.info(TAG, 'Background audio task started');
    } catch (error) {
      Logger.error(TAG, `start background task failed: ${JSON.stringify(error)}`);
    }
  }

  static async stop(context: common.UIAbilityContext): Promise<void> {
    if (!BackgroundService.running) {
      return;
    }
    try {
      await backgroundTaskManager.stopBackgroundRunning(context);
      BackgroundService.running = false;
      Logger.info(TAG, 'Background audio task stopped');
    } catch (error) {
      Logger.error(TAG, `stop background task failed: ${JSON.stringify(error)}`);
    }
  }
}
