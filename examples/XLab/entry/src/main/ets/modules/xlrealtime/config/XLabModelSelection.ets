import { RealtimeModel, RealtimeModels } from '@xmax/sdk';

export class XLabModelOption {
  readonly model: RealtimeModel;
  readonly displayName: string;
  readonly symbol: string;

  constructor(model: RealtimeModel, symbol: string) {
    this.model = model;
    this.displayName = RealtimeModels.realtime(model).displayName;
    this.symbol = symbol;
  }
}

export class XLabModelSelection {
  static readonly STORAGE_KEY: string = 'xlab.realtime.selectedModel';
  static readonly DEFAULT_MODEL: RealtimeModel = RealtimeModel.X2_0;
  static readonly OPTIONS: XLabModelOption[] = [
    new XLabModelOption(
      RealtimeModel.X2_0,
      'RealtimeModel.X2_0'
    ),
    new XLabModelOption(
      RealtimeModel.X2_1,
      'RealtimeModel.X2_1'
    ),
    new XLabModelOption(
      RealtimeModel.X2_2_SLA,
      'RealtimeModel.X2_2_SLA'
    )
  ];

  static initialize(): void {
    PersistentStorage.persistProp<string>(
      XLabModelSelection.STORAGE_KEY,
      XLabModelSelection.DEFAULT_MODEL
    );
    if (AppStorage.get<string>(XLabModelSelection.STORAGE_KEY) === 'x2.0-pro') {
      AppStorage.set<string>(XLabModelSelection.STORAGE_KEY, RealtimeModel.X2_1);
    }
  }

  static current(): RealtimeModel {
    const selectedModel: string | undefined = AppStorage.get<string>(
      XLabModelSelection.STORAGE_KEY
    );
    // 旧版本保存的 Pro 选择迁移到当前模型。
    if (selectedModel === 'x2.0-pro') {
      return RealtimeModel.X2_1;
    }
    const option: XLabModelOption | undefined = XLabModelSelection.OPTIONS.find(
      (item: XLabModelOption): boolean => item.model === selectedModel
    );
    return option?.model ?? XLabModelSelection.DEFAULT_MODEL;
  }
}
