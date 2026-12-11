import { RealtimeModel, RealtimeModels } from '@xmax/sdk';

export class XLabModelOption {
  readonly model: RealtimeModel;
  readonly displayName: string;

  constructor(model: RealtimeModel) {
    this.model = model;
    this.displayName = RealtimeModels.realtime(model).displayName;
  }
}

export class XLabModelSelection {
  static readonly STORAGE_KEY: string = 'xlab.realtime.selectedModel';
  static readonly DEFAULT_MODEL: RealtimeModel = RealtimeModel.X2_0;
  static readonly OPTIONS: XLabModelOption[] = Object.values(RealtimeModel).map(
    (model: RealtimeModel): XLabModelOption => new XLabModelOption(model)
  );

  static initialize(): void {
    PersistentStorage.persistProp<string>(
      XLabModelSelection.STORAGE_KEY,
      XLabModelSelection.DEFAULT_MODEL
    );
    const savedModel: string | undefined = AppStorage.get<string>(XLabModelSelection.STORAGE_KEY);
    const model: RealtimeModel = XLabModelSelection.resolve(savedModel);
    if (model !== savedModel) {
      AppStorage.set<string>(XLabModelSelection.STORAGE_KEY, model);
    }
  }

  static current(): RealtimeModel {
    return XLabModelSelection.resolve(AppStorage.get<string>(XLabModelSelection.STORAGE_KEY));
  }

  /** Migrates saved XLab choices to the corresponding canonical model IDs. */
  private static resolve(savedModel: string | undefined): RealtimeModel {
    switch (savedModel) {
      case 'x2.0-pro':
      case 'x2.0-sla':
      case 'x2.0-SLA':
        return RealtimeModel.X2_1;
      case 'x2.2-sla':
        return RealtimeModel.X2_2;
      default:
        const option: XLabModelOption | undefined = XLabModelSelection.OPTIONS.find(
          (item: XLabModelOption): boolean => item.model === savedModel
        );
        return option?.model ?? XLabModelSelection.DEFAULT_MODEL;
    }
  }
}
