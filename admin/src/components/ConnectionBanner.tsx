// 연결 배너(P80) — 서버가 잠깐 응답하지 않는 동안 화면 맨 위에 한 줄로 알린다.
//
// 종전엔 장애 중 패널마다 빨간 에러만 떴고, 서버가 돌아와도 탭을 다시 눌러야 살아났다 —
// 대표는 "고장 났다"와 "곧 돌아온다"를 구분할 수 없었다. 이 배너는 복구 감지(main.tsx의
// recovery)가 장애를 보고 있는 동안에만 보이고, 서버가 살아나면 실패했던 조회가 자동으로 다시
// 불리면서 함께 사라진다. 다음 행동이 "기다리면 된다"라는 것을 말하는 게 목적이다.
import { useSyncExternalStore } from "react";
import { WifiOff } from "lucide-react";
import type { RecoveryWatcher } from "@/lib/resilience";

export function ConnectionBanner({ watcher }: { watcher: RecoveryWatcher }) {
  const { outage } = useSyncExternalStore(watcher.subscribe, watcher.getState);
  if (!outage) return null;
  return (
    <div
      role="status"
      aria-live="polite"
      className="fixed inset-x-0 top-2 z-40 mx-auto flex w-fit max-w-[calc(100%-32px)] items-center gap-2 rounded-full border border-warn/30 bg-panel px-4 py-2 text-[13px] text-warn shadow-lg"
    >
      <WifiOff className="h-4 w-4 shrink-0" aria-hidden />
      <span className="break-keep">서버에 연결할 수 없어요 — 연결되면 자동으로 다시 불러와요</span>
    </div>
  );
}
