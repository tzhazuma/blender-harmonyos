import blender from 'libblender_harmony.so';

interface TerrainStats {
  ok: boolean;
  verts: number;
  tris: number;
  hull2d: number;
  area: number;
  ymin: number;
  ymax: number;
  genMs: number;
  ghostKeyA: number;
}

interface RenderStatus {
  surface: boolean;
  width: number;
  height: number;
  frames: number;
  gl: string;
  lastError: string;
  ghostWindow: boolean;
  ghostSurfaceW: number;
  ghostSurfaceH: number;
}

@Entry
@Component
struct Index {
  @State info: string = 'Blender 5.3.0-alpha (OHOS)';
  @State stats: string = 'generating...';
  @State glInfo: string = 'GL initializing...';
  @State fps: number = 0;
  @State resolution: number = 28;
  @State heightScale: number = 0.95;
  @State seed: number = 7;
  @State jitter: number = 0.9;
  @State wireframe: boolean = true;
  @State ghostState: string = '';

  private timerId: number = -1;
  private lastTouchX: number = 0;
  private lastTouchY: number = 0;
  private lastPinchDist: number = 0;
  private frameCount: number = 0;
  private lastFpsTime: number = 0;

  aboutToAppear(): void {
    try {
      this.info = blender.version();
    } catch (e) {
      this.info = 'native module load failed';
    }
    this.regenerate();
  }

  aboutToDisappear(): void {
    if (this.timerId >= 0) {
      clearInterval(this.timerId);
      this.timerId = -1;
    }
  }

  regenerate(): void {
    try {
      const raw: string = blender.generateTerrain(this.resolution, this.heightScale, this.seed, this.jitter);
      const s: TerrainStats = JSON.parse(raw) as TerrainStats;
      this.stats = 'verts ' + s.verts + ' | tris ' + s.tris + ' | hull ' + s.hull2d +
        ' | area ' + s.area.toFixed(3) + ' | gen ' + s.genMs.toFixed(1) + ' ms';
      this.ghostState = 'GHOST keyA->' + s.ghostKeyA;
      this.startRenderLoop();
    } catch (e) {
      this.stats = 'generate failed';
    }
  }

  startRenderLoop(): void {
    if (this.timerId >= 0) {
      return;
    }
    this.lastFpsTime = Date.now();
    this.timerId = setInterval(() => {
      try {
        const rc: number = blender.renderFrame();
        if (rc > 0) {
          this.frameCount++;
          const now = Date.now();
          if (now - this.lastFpsTime >= 600) {
            this.fps = Math.round(this.frameCount * 1000 / (now - this.lastFpsTime));
            this.frameCount = 0;
            this.lastFpsTime = now;
            const raw: string = blender.status();
            const st: RenderStatus = JSON.parse(raw) as RenderStatus;
            if (st.gl.length > 0) {
              this.glInfo = st.gl;
            }
            this.ghostState = st.ghostWindow ? 'GHOST bridge surface attached' : ('GHOST surface ' + st.width + 'x' + st.height);
          }
        }
      } catch (e) {
        // keep timer alive
      }
    }, 16);
  }

  distance2(x1: number, y1: number, x2: number, y2: number): number {
    const dx = x2 - x1;
    const dy = y2 - y1;
    return Math.sqrt(dx * dx + dy * dy);
  }

  handleTouch(event: TouchEvent): void {
    const touches = event.touches;
    if (event.type === TouchType.Down) {
      if (touches.length === 1) {
        this.lastTouchX = touches[0].x;
        this.lastTouchY = touches[0].y;
      } else if (touches.length >= 2) {
        this.lastPinchDist = this.distance2(touches[0].x, touches[0].y, touches[1].x, touches[1].y);
      }
    } else if (event.type === TouchType.Move) {
      if (touches.length === 1) {
        const dx = touches[0].x - this.lastTouchX;
        const dy = touches[0].y - this.lastTouchY;
        this.lastTouchX = touches[0].x;
        this.lastTouchY = touches[0].y;
        try {
          blender.orbit(dx, dy);
        } catch (e) {
        }
      } else if (touches.length >= 2) {
        const d = this.distance2(touches[0].x, touches[0].y, touches[1].x, touches[1].y);
        if (this.lastPinchDist > 0) {
          try {
            blender.zoom((d - this.lastPinchDist) * 0.06);
          } catch (e) {
          }
        }
        this.lastPinchDist = d;
      }
    }
  }

  build() {
    Stack({ alignContent: Alignment.TopStart }) {
      XComponent({ id: 'blender_surface', type: XComponentType.SURFACE, libraryname: 'blender_harmony' })
        .width('100%')
        .height('100%')
        .onTouch((event: TouchEvent) => this.handleTouch(event))

      Column({ space: 6 }) {
        Text('Blender for OpenHarmony')
          .fontSize(20)
          .fontWeight(FontWeight.Bold)
          .fontColor('#ffffff')
        Text(this.info)
          .fontSize(11)
          .fontColor('#9fb3d1')
        Text(this.stats)
          .fontSize(11)
          .fontColor('#7ee2a8')
        Text('GL: ' + this.glInfo)
          .fontSize(10)
          .fontColor('#8a9bb5')
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text('FPS ' + this.fps + ' | ' + this.ghostState)
          .fontSize(11)
          .fontColor('#ffd27d')

        Row({ space: 8 }) {
          Text('Res ' + this.resolution)
            .fontSize(12)
            .fontColor('#e6eefc')
            .width(70)
          Slider({ value: this.resolution, min: 8, max: 56, step: 4 })
            .layoutWeight(1)
            .onChange((value: number) => {
              this.resolution = Math.round(value);
            })
        }.width('100%')

        Row({ space: 8 }) {
          Text('Height ' + this.heightScale.toFixed(2))
            .fontSize(12)
            .fontColor('#e6eefc')
            .width(70)
          Slider({ value: this.heightScale, min: 0.2, max: 2.0, step: 0.05 })
            .layoutWeight(1)
            .onChange((value: number) => {
              this.heightScale = value;
            })
        }.width('100%')

        Row({ space: 8 }) {
          Text('Seed ' + this.seed)
            .fontSize(12)
            .fontColor('#e6eefc')
            .width(70)
          Slider({ value: this.seed, min: 1, max: 48, step: 1 })
            .layoutWeight(1)
            .onChange((value: number) => {
              this.seed = Math.round(value);
            })
        }.width('100%')

        Row({ space: 8 }) {
          Button('Generate')
            .fontSize(12)
            .height(30)
            .onClick(() => this.regenerate())
          Button(this.wireframe ? 'Wire: ON' : 'Wire: OFF')
            .fontSize(12)
            .height(30)
            .onClick(() => {
              this.wireframe = !this.wireframe;
              try {
                blender.setWireframe(this.wireframe ? 1 : 0);
              } catch (e) {
              }
            })
          Button('Reset view')
            .fontSize(12)
            .height(30)
            .onClick(() => {
              try {
                blender.resetCamera();
              } catch (e) {
              }
            })
        }
      }
      .alignItems(HorizontalAlign.Start)
      .padding(12)
      .margin(8)
      .width('96%')
      .backgroundColor('#cc0a0f1a')
      .borderRadius(12)
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#080b12')
  }
}
