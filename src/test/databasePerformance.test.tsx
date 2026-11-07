import { act } from "react";
import { createRoot, type Root } from "react-dom/client";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import AdminAutoPipeline from "@/components/admin/AdminAutoPipeline";

const mocks = vi.hoisted(() => ({ rpc: vi.fn(), toast: vi.fn() }));
vi.mock("@/integrations/supabase/client", () => ({ supabase: { rpc: mocks.rpc } }));
vi.mock("@/hooks/use-toast", () => ({ toast: mocks.toast }));

let root: Root | undefined;
let container: HTMLDivElement | undefined;
function render(element: React.ReactNode) {
  container = document.createElement("div");
  document.body.appendChild(container);
  root = createRoot(container);
  act(() => root?.render(element));
}

describe("pipeline database request budget", () => {
  beforeEach(() => {
    vi.useFakeTimers();
    mocks.rpc.mockReset();
    mocks.toast.mockReset();
    mocks.rpc.mockResolvedValue({ data: { jobs: [], recent: [] }, error: null });
    Object.defineProperty(document, "visibilityState", { configurable: true, value: "visible" });
  });
  afterEach(() => { act(() => root?.unmount()); container?.remove(); root = undefined; vi.useRealTimers(); });

  it("replaces 22 reads with one summary request per refresh", async () => {
    render(<AdminAutoPipeline />);
    await act(async () => {});
    expect(mocks.rpc).toHaveBeenCalledTimes(1);
    expect(mocks.rpc).toHaveBeenCalledWith("admin_pipeline_summary");
    await act(async () => { vi.advanceTimersByTime(30_000); });
    expect(mocks.rpc).toHaveBeenCalledTimes(2);
  });

  it("does not poll in a hidden tab and refreshes on return", async () => {
    render(<AdminAutoPipeline />);
    await act(async () => {});
    Object.defineProperty(document, "visibilityState", { configurable: true, value: "hidden" });
    await act(async () => { vi.advanceTimersByTime(90_000); });
    expect(mocks.rpc).toHaveBeenCalledTimes(1);
    Object.defineProperty(document, "visibilityState", { configurable: true, value: "visible" });
    await act(async () => { document.dispatchEvent(new Event("visibilitychange")); });
    expect(mocks.rpc).toHaveBeenCalledTimes(2);
  });

  it("prevents overlapping summary requests", async () => {
    mocks.rpc.mockReturnValue(new Promise(() => {}));
    render(<AdminAutoPipeline />);
    await act(async () => { vi.advanceTimersByTime(90_000); });
    expect(mocks.rpc).toHaveBeenCalledTimes(1);
  });

  it("reports denied or failed reads instead of replacing data with zero", async () => {
    mocks.rpc.mockResolvedValue({ data: null, error: new Error("Access denied") });
    render(<AdminAutoPipeline />);
    await act(async () => {});
    expect(mocks.toast).toHaveBeenCalledWith(expect.objectContaining({ description: "Access denied", variant: "destructive" }));
  });
});