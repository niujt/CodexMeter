<script setup lang="ts">
import { computed, ref, watch, onMounted, onUnmounted, nextTick } from "vue";
import { save, open } from "@tauri-apps/plugin-dialog";
import { writeFile } from "@tauri-apps/plugin-fs";
import {
  ChevronRight,
  House,
  ChartNoAxesCombined,
  Cpu,
  Folder,
  Crosshair,
  History,
  RefreshCw,
  Receipt,
  Settings,
  ShieldCheck,
  FolderOpen,
  FolderPlus,
  Copy,
  Pin,
  CreditCard,
  Wallet,
} from "@lucide/vue";
import { useDesktop } from "../desktop";
import {
  tokens,
  exact,
  replySpeed,
  quotaDisplay,
  duration,
  hours,
  type ResetEvent,
} from "../types";
import {
  historyPageSize, hourlySlots, lastHistoryPage, modelRanks, projectLabels, projectPeriods,
  projectRecordsFor, rankModels, recordsInRange, type ModelRank, type ProjectPeriod,
} from "../dashboard";
import { receiptPNG } from "../receipt";
import TrendChart from "./TrendChart.vue";
import Modal from "./Modal.vue";
import SettingsModal from "./SettingsModal.vue";
import PermissionCenter from "./PermissionCenter.vue";
import ApiPanel from "./ApiPanel.vue";
import { useApiAccounts, type ApiProvider } from "../apiAccounts";
const desktop = useDesktop(),
  state = desktop.state;
const accounts = useApiAccounts(desktop.command);
const main = ref<HTMLElement>();
const refreshMenu = ref<HTMLDetailsElement>();
const historyTable = ref<HTMLElement>();
const permissionCenter = ref<InstanceType<typeof PermissionCenter>>();
const modelRank = ref<ModelRank>("tokens");
const settingsTab = ref("通用"), settingsProvider = ref<ApiProvider>("openai");
const sections = [
  { name: "健康报告", icon: House },
  { name: "使用趋势", icon: ChartNoAxesCombined },
  { name: "模型与效率", icon: Cpu },
  { name: "项目与用量", icon: Folder },
  { name: "预测与风险", icon: Crosshair },
  { name: "历史记录", icon: History },
  { name: "API 用量与费用", icon: CreditCard },
  { name: "DeepSeek 余额", icon: Wallet },
];
const section = ref("健康报告"),
  settings = ref(false),
  receipt = ref<string | null>(null),
  receiptBytes = ref<Uint8Array | null>(null);
const apiProvider = computed<ApiProvider | null>(() => section.value === 'API 用量与费用' ? 'openai' : section.value === 'DeepSeek 余额' ? 'deepseek' : null);
function openSettings() { settingsTab.value = '通用'; settings.value = true; }
function openApiSettings(provider: ApiProvider) { settingsTab.value = 'API'; settingsProvider.value = provider; settings.value = true; }
const refreshBusy = computed(() => apiProvider.value
  ? accounts.states[apiProvider.value].busy
  : state.busy);
const refreshDisabled = computed(() => {
  const provider = apiProvider.value;
  if (provider) {
    const status = accounts.states[provider];
    return status.busy || (!status.configured && !status.error);
  }
  return !state.preferences.directory || state.busy;
});
const granularity = ref("daily"),
  projectRange = ref<ProjectPeriod>("week"),
  fullPaths = ref(false),
  selectedPath = ref<string | null>(null);
const selectedPeriod = computed<ProjectPeriod>(() => section.value === "健康报告" ? "week" : projectRange.value);
const selectedProject = computed(() => {
  if (selectedPath.value === null) return null;
  const rows = section.value === "健康报告" ? snapshot.value?.projects : projects.value;
  return rows?.find(p => p.name === selectedPath.value) ?? null;
});
const historyDays = ref(30),
  historyModel = ref<string | null>(null),
  historyProject = ref<string | null>(null),
  filter = ref(""),
  page = ref(1);
const resetPreview = 2;
const resetEvents = ref<ResetEvent[]>([]),
  resetBusy = ref(false),
  resetError = ref(""),
  resetLoaded = ref(false),
  showAllResets = ref(false);
const snapshot = computed(() => state.snapshot),
  quota = computed(() => quotaDisplay(snapshot.value?.sevenDayRate ?? null, snapshot.value?.mainRateSampledAt, state.now)),
  primaryQuota = computed(() => quotaDisplay(snapshot.value?.primaryRate ?? null, snapshot.value?.primaryRateSampledAt, state.now)),
  sparkQuota = computed(() => quotaDisplay(snapshot.value?.sparkRate ?? null, snapshot.value?.sparkRateSampledAt, state.now)),
  remaining = computed(() => quota.value.recordedRemaining);
const speed = computed(() =>
  replySpeed(snapshot.value?.replySpeedSamples ?? [], state.now),
);
const prediction = computed(() =>
  quota.value.remaining === null ? null : snapshot.value?.prediction,
);
const health = computed(() =>
  quota.value.remaining === null
    ? (remaining.value === null ? "等待新周期数据" : "等待新额度采样")
    : (prediction.value?.health ?? "样本不足"),
);
const subtitles: Record<string, string> = {
  健康报告: "本机 Codex 用量、额度和近期效率。",
  使用趋势: "按 Token 计数增量归属实际发生的日期和小时。",
  模型与效率: "近 7 天 · 有效轮次来自配对的用户消息和最终回答，耗时包含整个轮次。",
  项目与用量: "按会话工作目录归类，不读取项目源码。",
  预测与风险: "按 1 / 6 / 24 小时额度变化加权，样本不足时采用周期平均速度。",
  历史记录: "按小时、模型和目录汇总最近 30 天 Token 增量。",
  'API 用量与费用': 'OpenAI 官方组织数据 · 本月按 UTC 统计',
  'DeepSeek 余额': 'DeepSeek 官方账户 · 按币种查看余额',
};
const points = computed(() =>
  granularity.value === "daily"
    ? (snapshot.value?.dailyUsage ?? [])
    : snapshot.value ? hourlySlots(snapshot.value.hourlyUsage, snapshot.value.observedAt) : [],
);
const projects = computed(() => {
  const rows =
    projectRange.value === "today"
      ? snapshot.value?.todayProjects
      : projectRange.value === "month"
        ? snapshot.value?.monthProjects
        : snapshot.value?.projects;
  const values = [...(rows ?? [])];
  for (const path of state.preferences.followedPaths)
    if (!values.some((r) => r.name === path))
      values.push({
        name: path,
        tokens: 0,
        sessions: 0,
        requests: 0,
        averageTurnSeconds: null,
        cacheHitRate: null,
        lastActive: null,
      });
  return values;
});
const projectTotal = computed(() =>
  projects.value.reduce((sum, r) => sum + r.tokens, 0),
);
const models = computed(
  () =>
    snapshot.value?.models.filter(
      (m) => !m.name.toLowerCase().includes("spark"),
    ) ?? [],
);
const modelTotal = computed(() =>
  models.value.reduce((sum, m) => sum + m.tokens, 0),
);
const rankedModels = computed(() => rankModels(models.value, modelRank.value));
const modelOptions = computed(() => [...new Set(snapshot.value?.records.map(r => r.model))]);
const projectOptions = computed(() => [...new Set(snapshot.value?.records.map(r => r.project))]);
const labels = computed(() => projectLabels([
  ...projectOptions.value,
  ...projects.value.map(p => p.name),
  ...(snapshot.value?.projects.map(p => p.name) ?? []),
]));
const recordsByDate = computed(() => snapshot.value
  ? recordsInRange(snapshot.value.records, historyDays.value, snapshot.value.observedAt)
  : []);
const records = computed(() => {
  const query = filter.value.toLowerCase().trim();
  return recordsByDate.value.filter(r =>
    (historyModel.value === null || r.model === historyModel.value) &&
    (historyProject.value === null || r.project === historyProject.value) &&
    (!query || `${r.project} ${r.model}`.toLowerCase().includes(query)),
  );
});
const maxPage = computed(() => lastHistoryPage(records.value.length));
const visibleRecords = computed(() =>
  records.value.slice((page.value - 1) * historyPageSize, page.value * historyPageSize),
);
const recordTotal = computed(() => records.value.reduce((sum, r) => sum + r.tokens, 0));
const historyFiltered = computed(() => historyDays.value !== 30 ||
  historyModel.value !== null || historyProject.value !== null || filter.value.length > 0);
const projectRecords = computed(() => snapshot.value && selectedProject.value
  ? projectRecordsFor(snapshot.value.records, selectedProject.value.name, selectedPeriod.value, snapshot.value.observedAt)
  : []);
function clearFilters() {
  historyModel.value = null;
  historyProject.value = null;
  filter.value = "";
  historyDays.value = 30;
  page.value = 1;
}
async function goToPage(value: number) {
  page.value = Math.max(1, Math.min(value, maxPage.value));
  await nextTick();
  historyTable.value?.focus({ preventScroll: true });
  historyTable.value?.scrollIntoView({ block: "start" });
}
watch(maxPage, value => {
  if (page.value > value) void goToPage(value);
});
watch([historyModel, historyProject, historyDays, filter], () => { page.value = 1; });
watch(modelOptions, values => {
  if (historyModel.value !== null && !values.includes(historyModel.value)) historyModel.value = null;
});
watch(projectOptions, values => {
  if (historyProject.value !== null && !values.includes(historyProject.value)) historyProject.value = null;
});
watch(selectedProject, project => { if (!project) selectedPath.value = null; });
watch(
  () => snapshot.value?.contextId,
  () => {
    resetEvents.value = [];
    resetLoaded.value = false;
    resetError.value = "";
    showAllResets.value = false;
  },
);
watch(
  () => snapshot.value?.dataPath,
  () => {
    selectedPath.value = null;
    feedback("");
    clearFilters();
  },
);
const unread = computed(
  () =>
    state.permissions.filter(
      (e) => e.status === "new" && e.attention !== "info",
    ).length,
);
let feedbackTimer: ReturnType<typeof setTimeout> | undefined;
const actionMessage = ref("");
function feedback(value: string) {
  clearTimeout(feedbackTimer);
  actionMessage.value = value;
  if (value) feedbackTimer = setTimeout(() => { actionMessage.value = ""; }, 3000);
}
function closeMenu(restoreFocus = false) {
  if (!refreshMenu.value?.open) return;
  refreshMenu.value.open = false;
  if (restoreFocus) refreshMenu.value.querySelector("summary")?.focus();
}
function outsideMenu(event: Event) {
  if (!refreshMenu.value?.contains(event.target as Node)) closeMenu();
}
function refresh(force = false) {
  closeMenu(force);
  if (refreshDisabled.value) return;
  if (apiProvider.value) void accounts.load(apiProvider.value, true);
  else void desktop.refresh(force);
}
function changeSection(name: string) {
  closeMenu();
  feedback("");
  section.value = name;
  page.value = 1;
  main.value?.scrollTo({ top: 0 });
}
async function showRequests() {
  changeSection("健康报告");
  await nextTick();
  permissionCenter.value?.reveal();
}
function key(event: KeyboardEvent) {
  if (event.isComposing || settings.value || receipt.value || selectedProject.value) return;
  if (event.key === "Escape" && refreshMenu.value?.open) {
    event.preventDefault();
    closeMenu(true);
    return;
  }
  if (!(event.ctrlKey || event.metaKey) || event.altKey || event.shiftKey) return;
  if (event.key.toLowerCase() === "r") {
    event.preventDefault();
    refresh();
    return;
  }
  if (event.target instanceof HTMLInputElement || event.target instanceof HTMLSelectElement) return;
  if (/^[1-8]$/.test(event.key)) {
    event.preventDefault();
    changeSection(sections[Number(event.key) - 1]!.name);
  }
}
onMounted(() => {
  window.addEventListener("keydown", key);
  document.addEventListener("pointerdown", outsideMenu);
  document.addEventListener("focusin", outsideMenu);
});
onUnmounted(() => {
  window.removeEventListener("keydown", key);
  document.removeEventListener("pointerdown", outsideMenu);
  document.removeEventListener("focusin", outsideMenu);
  clearTimeout(feedbackTimer);
  closeReceipt();
});
const receiptBusy = ref(false);
const receiptSummary = ref("");
const receiptDate = ref("");
const receiptError = ref("");
async function preview() {
  const source = snapshot.value;
  if (!source || receiptBusy.value) return;
  receiptBusy.value = true;
  try {
    closeReceipt();
    const data = await receiptPNG(source);
    if (snapshot.value?.dataPath !== source.dataPath || settings.value || selectedProject.value) return;
    receiptDate.value = source.dailyUsage.at(-1)?.date ?? source.observedAt.slice(0, 10);
    const from = source.dailyUsage[0]?.date;
    receiptSummary.value = (from ? from + " 至 " + receiptDate.value : "近 7 天") +
      " · " + exact(source.lastSevenDays.total) + " Token";
    receiptBytes.value = data;
    receipt.value = URL.createObjectURL(
      new Blob([data as BlobPart], { type: "image/png" }),
    );
  } catch (error) {
    desktop.fail(error);
  } finally {
    receiptBusy.value = false;
  }
}
function closeReceipt() {
  if (receipt.value) URL.revokeObjectURL(receipt.value);
  receipt.value = null;
  receiptBytes.value = null;
  receiptError.value = "";
}
async function exportReceipt() {
  if (!receiptBytes.value || receiptBusy.value) return;
  receiptBusy.value = true;
  receiptError.value = "";
  try {
    const path = await save({
      defaultPath: `Codex-Health-周用量-${receiptDate.value}.png`,
      filters: [{ name: "PNG 图片", extensions: ["png"] }],
    });
    if (!path) return;
    await writeFile(path, receiptBytes.value);
    closeReceipt();
    feedback("小票已保存");
  } catch (error) {
    receiptError.value = "保存失败，请重新选择保存位置。" + String(error);
  } finally {
    receiptBusy.value = false;
  }
}
async function addProject() {
  try {
    const path = await open({
      directory: true,
      multiple: false,
      title: "添加关注项目目录（仅保存路径）",
    });
    if (
      typeof path === "string" &&
      !state.preferences.followedPaths.includes(path)
    )
      await desktop.updatePreferences({
        ...state.preferences,
        followedPaths: [...state.preferences.followedPaths, path].sort(),
      });
  } catch (error) {
    desktop.fail(error);
  }
}
async function removeProject(path: string) {
  try {
    await desktop.updatePreferences({
      ...state.preferences,
      followedPaths: state.preferences.followedPaths.filter((p) => p !== path),
    });
    feedback("已取消关注，目录和用量记录仍保留");
  } catch (error) {
    desktop.fail(error);
  }
}
async function openProject(path: string) {
  try {
    await desktop.command("open_project", { path });
  } catch (error) {
    desktop.fail(error);
  }
}
async function copy(path: string) {
  try {
    await navigator.clipboard.writeText(path);
    feedback("路径已复制");
  } catch {
    feedback("无法复制路径，请选中完整路径后复制。");
  }
}
async function resets() {
  if (resetBusy.value) return;
  resetBusy.value = true;
  resetError.value = "";
  const context = snapshot.value?.contextId;
  try {
    const events = await desktop.command<ResetEvent[]>("get_reset_history");
    if (snapshot.value?.contextId !== context) return;
    resetEvents.value = events;
    showAllResets.value = false;
    resetLoaded.value = true;
  } catch (error) {
    if (snapshot.value?.contextId === context) resetError.value = String(error);
  } finally {
    resetBusy.value = false;
  }
}
function resetTitle(kind: string) {
  return kind === "granted"
    ? "已获得重置次数"
    : ["used", "redeemed"].includes(kind)
      ? "已使用重置次数"
      : "其他重置记录";
}
</script>
<template>
  <div class="shell" :data-theme="state.preferences.appearance">
    <aside>
      <div class="brand">
        <img :src="desktop.icon.value" alt="Codex Health" /><span
          >Codex Health</span
        >
      </div>
      <div class="side-label">用量</div>
      <nav aria-label="用量页面">
        <button
          v-for="(item, index) in sections"
          :title="item.name + ' · Ctrl+' + (index + 1)"
          :key="item.name"
          :class="{ selected: section === item.name }"
          :aria-current="section === item.name ? 'page' : undefined"
          @click="changeSection(item.name)"
        >
          <component :is="item.icon" :size="18" /><span>{{ item.name }}</span>
        </button>
      </nav>
      <div class="side-footer">
        <ShieldCheck :size="15" />本机统计
        <button v-if="unread" class="unread" :aria-label="'查看 ' + unread + ' 条需要关注的权限请求'"
                title="查看权限请求" @click="showRequests">{{ unread }}</button>
      </div>
    </aside>
    <div class="main">
      <header>
        <span>{{ section }}</span>
        <div class="toolbar">
          <button
            v-if="!apiProvider"
            @click="preview"
            :disabled="!snapshot || state.busy || receiptBusy"
            title="导出周用量小票"
          >
            <Receipt :size="17" />导出小票</button
          ><button
            @click="refresh()"
            :disabled="refreshDisabled"
            :title="apiProvider ? '刷新本页官方 API · Ctrl+R' : '刷新本机用量 · Ctrl+R'"
          >
            <RefreshCw :size="17" :class="{ spinning: refreshBusy }" />
            {{ apiProvider ? '刷新 API' : '刷新' }}
          </button>
          <details v-if="!apiProvider" ref="refreshMenu" class="refresh-menu">
            <summary aria-label="刷新选项" title="刷新选项">⌄</summary>
            <button @click="refresh(true)" :disabled="refreshDisabled">重新读取全部记录</button>
          </details>
          <span class="toolbar-rule"></span
          ><button @click="openSettings" title="设置" aria-label="设置">
            <Settings :size="18" />
          </button>
        </div>
      </header>
      <main ref="main">
        <div v-if="state.error && !apiProvider" class="notice" role="alert">
          {{ state.error }}
          <div v-if="snapshot && state.usageFailed && state.preferences.directory && !state.busy" class="actions">
            <span>当前保留上次读取的结果。</span>
            <button @click="refresh()">重试读取</button>
          </div>
        </div>
        <div v-if="state.busy && !apiProvider" class="loading" role="status">
          <RefreshCw :size="14" class="spinning" />正在检查用量文件…
        </div>
        <div class="page-heading">
          <div>
            <h1>{{ section }}</h1>
            <p>{{ subtitles[section] }}</p>
            <small v-if="snapshot && !apiProvider"
              >最近检查 {{ new Date(snapshot.observedAt).toLocaleString() }} ·
              最新记录
              {{
                snapshot.lastUpdated
                  ? new Date(snapshot.lastUpdated).toLocaleString()
                  : "暂无"
              }}</small
            >
          </div>
          <span v-if="snapshot && !apiProvider" class="health"
            ><ShieldCheck :size="15" />{{ health }}</span
          >
        </div>
        <ApiPanel v-if="apiProvider" :key="apiProvider" :provider="apiProvider" :accounts="accounts" @settings="openApiSettings" />
        <template v-else-if="!snapshot">
          <div class="empty">
          <img
            :src="desktop.icon.value"
            width="76"
            height="76"
            alt="Codex Health"
          />
          <h2>{{ state.busy ? "正在读取用量…" : state.preferences.directory
            ? (state.error ? "目录读取失败" : "等待用量数据") : "选择 Codex 数据目录" }}</h2>
          <p>
            {{
              state.preferences.directory
                ? (state.error ? "请检查目录权限，或重新选择目录。" : "正在准备当前目录的统计。")
                : "选择 Codex 主目录或会话目录。"
            }}<br />所有统计在本机完成。
          </p>
          <button
            class="primary"
            @click="desktop.choose"
            :disabled="state.busy"
          >
            <FolderOpen :size="17" />{{ state.preferences.directory ? "重新选择目录" : "选择 Codex 数据目录" }}</button>
          <button v-if="state.preferences.directory && state.error" @click="refresh()" :disabled="state.busy">重试读取</button>
          <small>Windows 通常位于用户目录下的 .codex</small>
          </div>
          <PermissionCenter v-if="section === '健康报告' && state.permissions.length"
                            ref="permissionCenter" :desktop="desktop" />
        </template>
        <template v-else
          ><div v-if="snapshot.warnings.length" class="notice">
            {{ snapshot.warnings.join("；") }}
          </div>
          <template v-if="section === '健康报告'">
            <div class="metrics quota-strip">
              <div>
                <label>7 天剩余额度{{ quota.stale && remaining !== null ? ' · 上次记录' : '' }}</label>
                <strong>{{ remaining === null ? "—" : remaining + "%" }}</strong>
                <progress v-if="remaining !== null" :value="remaining" max="100" aria-label="7 天剩余额度" />
                <small v-if="snapshot.sevenDayRate">{{ quota.label }}</small>
                <small v-if="remaining !== null && snapshot.sevenDayRate">
                  重置于 {{ new Date(snapshot.sevenDayRate.resetsAt).toLocaleString() }}
                </small>
                <small v-else>{{ snapshot.quotaWaitingMessage || '等待额度采样' }}</small>
              </div>
              <div v-if="snapshot.primaryRate?.windowMinutes === 300">
                <label>5 小时剩余额度{{ primaryQuota.stale ? ' · 上次记录' : '' }}</label>
                <strong>{{ primaryQuota.recordedRemaining === null ? "—" : primaryQuota.recordedRemaining + "%" }}</strong>
                <progress v-if="primaryQuota.recordedRemaining !== null" :value="primaryQuota.recordedRemaining" max="100" aria-label="5 小时剩余额度" />
                <small>{{ primaryQuota.label }}</small>
              </div>
              <div v-if="snapshot.sparkRate">
                <label>Spark 剩余额度{{ sparkQuota.stale ? ' · 上次记录' : '' }}</label>
                <strong>{{ sparkQuota.recordedRemaining === null ? "—" : sparkQuota.recordedRemaining + "%" }}</strong>
                <progress v-if="sparkQuota.recordedRemaining !== null" :value="sparkQuota.recordedRemaining" max="100" aria-label="Spark 剩余额度" />
                <small>{{ sparkQuota.label }}</small>
              </div>
            </div>
            <div class="metrics local-stats">
              <div>
                <label>今日用量</label
                ><strong>{{ tokens(snapshot.today.total) }}</strong
                ><small
                  >输入 {{ tokens(snapshot.today.input) }} · 输出
                  {{ tokens(snapshot.today.output) }}</small
                >
              </div>
              <div>
                <label>近 7 天用量</label
                ><strong>{{ tokens(snapshot.lastSevenDays.total) }}</strong
                ><small>近 7 个自然日 Token 消耗</small>
              </div>
              <div>
                <label>平均回复速度</label
                ><strong
                  >{{ speed ? speed.tokensPerSecond.toFixed(1) : "—"
                  }}<span v-if="speed" class="unit"> tokens/s</span></strong
                ><small>{{
                  speed
                    ? `近 15 分钟 · ${speed.sampleCount} 个有效轮次`
                    : "近 15 分钟暂无样本"
                }}</small>
              </div>
            </div>
            <section class="flat">
              <div class="section-heading">
                <h2><button class="section-link" @click="granularity = 'daily'; changeSection('使用趋势')" title="查看使用趋势">使用趋势 <ChevronRight :size="15" /></button></h2>
                <small>近 7 天 · Token</small>
              </div>
              <TrendChart :days="snapshot.dailyUsage" />
            </section>
            <div class="two-columns">
              <section class="flat">
                <div class="section-heading">
                  <h2><button class="section-link" @click="changeSection('模型与效率')" title="查看模型与效率">模型与效率 <ChevronRight :size="15" /></button></h2>
                  <small>近 7 天</small>
                </div>
                <div v-for="m in models.slice(0, 3)" :key="m.name" class="rank">
                  <div>
                    <span :title="m.name">{{ m.name }}</span
                    ><span>{{ tokens(m.tokens) }}</span>
                  </div>
                  <progress
                    :value="m.tokens"
                    :max="Math.max(1, snapshot.lastSevenDays.total)"
                  /><small
                    >{{ m.requests }} 个有效轮次 · 平均
                    {{ duration(m.averageTurnSeconds) }}</small
                  >
                </div>
                <p v-if="!models.length" class="muted">暂无模型记录</p>
              </section>
              <section class="flat">
                <div class="section-heading">
                  <h2><button class="section-link" @click="projectRange = 'week'; changeSection('项目与用量')" title="查看项目与用量">活跃项目 <ChevronRight :size="15" /></button></h2>
                  <small>近 7 天</small>
                </div>
                <button
                  v-for="p in snapshot.projects.slice(0, 4)"
                  :key="p.name"
                  class="project-row"
                  @click="selectedPath = p.name"
                >
                  <Folder :size="16" /><span :title="p.name">{{
                    labels.get(p.name)
                  }}</span
                  ><small
                    >{{
                      Math.round(
                        (p.tokens / Math.max(1, snapshot.lastSevenDays.total)) *
                          100,
                      )
                    }}%</small
                  >
                </button>
                <p v-if="!snapshot.projects.length" class="muted">
                  暂无项目记录
                </p>
              </section>
            </div>
            <div class="footer-metrics">
              <div><label>本机记录</label>{{ snapshot.fileCount }} 个文件</div>
              <div>
                <label>本月用量</label>{{ tokens(snapshot.thisMonth.total) }}
              </div>
              <div>
                <label>当前上下文</label
                >{{
                  snapshot.contextWindow
                    ? `${tokens(snapshot.currentContextUsed)} / ${tokens(snapshot.contextWindow)}`
                    : "暂无"
                }}
              </div>
              <div><label>会话</label>{{ snapshot.sessionCount }} 个</div>
            </div>
            <PermissionCenter ref="permissionCenter" :desktop="desktop" />
          </template>
          <template v-else-if="section === '使用趋势'"
            ><div class="filter-row">
              <div class="segments">
                <button
                  :aria-pressed="granularity === 'daily'"
                  :class="{ active: granularity === 'daily' }"
                  @click="granularity = 'daily'"
                >
                  按天</button
                ><button
                  :aria-pressed="granularity === 'hourly'"
                  :class="{ active: granularity === 'hourly' }"
                  @click="granularity = 'hourly'"
                >
                  近 24 小时
                </button>
              </div>
              <small
                >总计
                {{ tokens(points.reduce((sum, p) => sum + (p.tokens ?? 0), 0)) }}
                Token</small
              >
            </div>
            <section class="flat">
              <div class="section-heading">
                <h2>
                  {{ granularity === "daily" ? "近 7 天" : "近 24 小时" }} Token
                  趋势
                </h2>
                <small
                  >峰值
                  {{
                    tokens(Math.max(0, ...points.map((p) => p.tokens ?? 0)))
                  }}</small
                >
              </div>
              <TrendChart
                v-if="points.length"
                :days="points"
                :hourly="granularity === 'hourly'"
              />
              <p v-else class="muted">暂无趋势样本</p>
            </section>
            <div class="metrics compact">
              <div>
                <label>今天</label
                ><strong>{{ tokens(snapshot.today.total) }}</strong>
              </div>
              <div>
                <label>近 7 天</label
                ><strong>{{ tokens(snapshot.lastSevenDays.total) }}</strong>
              </div>
              <div>
                <label>本月</label
                ><strong>{{ tokens(snapshot.thisMonth.total) }}</strong>
              </div>
            </div></template
          >
          <template v-else-if="section === '模型与效率'"
            ><div v-if="models.length" class="filter-row">
              <label for="model-order">排序</label>
              <select id="model-order" v-model="modelRank">
                <option v-for="(label, value) in modelRanks" :key="value" :value="value">{{ label }}</option>
              </select>
              <small>从高到低 · 样本不足排在最后</small>
            </div>
            <section v-for="m in rankedModels" :key="m.name" class="flat">
              <div class="section-heading">
                <h2 class="model-name" :title="m.name"><Cpu :size="17" />{{ m.name }}</h2>
                <span
                  >{{ Math.round((m.tokens / Math.max(1, modelTotal)) * 100) }}%
                  占比</span
                >
              </div>
              <progress :value="m.tokens" :max="Math.max(1, modelTotal)" />
              <div class="model-metrics">
                <div>
                  <label>Token</label><b>{{ tokens(m.tokens) }}</b>
                </div>
                <div>
                  <label>有效轮次</label><b>{{ m.requests }} 次</b>
                </div>
                <div>
                  <label>平均轮次耗时</label
                  ><b>{{ duration(m.averageTurnSeconds) }}</b>
                </div>
                <div title="缓存命中率 = cached_input_tokens / input_tokens">
                  <label>缓存命中率</label
                  ><b>{{
                    m.cacheHitRate === null
                      ? "样本不足"
                      : `${(m.cacheHitRate * 100).toFixed(1)}%`
                  }}</b>
                </div>
              </div>
            </section>
            <p v-if="!models.length" class="muted">暂无模型样本</p></template
          >
          <template v-else-if="section === '项目与用量'"
            ><div class="filter-row">
              <div class="segments">
                <button
                  v-for="(label, range) in projectPeriods"
                  :key="range"
                  :class="{ active: projectRange === range }"
                  :aria-pressed="projectRange === range"
                  @click="projectRange = range"
                >
                  {{ label }}
                </button>
              </div>
              <label class="check-row"
                ><input v-model="fullPaths" type="checkbox" />完整路径</label
              ><button @click="addProject">
                <FolderPlus :size="15" />添加项目目录
              </button>
            </div>
            <small
              >{{ projects.length }} 个项目 ·
              {{ tokens(projectTotal) }} Token</small
            >
            <section
              v-for="p in projects"
              :key="p.name"
              class="project-card flat"
            >
              <button class="project-open" :title="p.name" @click="selectedPath = p.name">
                <Folder :size="18" />
                <div>
                  <b>{{ fullPaths ? p.name : labels.get(p.name) }}</b
                  ><small
                    >{{ p.sessions }} 个会话 ·
                    {{
                      p.lastActive
                        ? `最近活动 ${new Date(p.lastActive).toLocaleString()}`
                        : "暂无记录"
                    }}</small
                  >
                </div>
                <span
                  >{{ tokens(p.tokens) }} ·
                  {{
                    Math.round((p.tokens / Math.max(1, projectTotal)) * 100)
                  }}%</span
                >
              </button>
              <div class="actions">
                <small v-if="state.preferences.followedPaths.includes(p.name)"
                  ><Pin :size="12" />已关注</small
                ><button @click="copy(p.name)">
                  <Copy :size="13" />复制路径</button
                ><button @click="openProject(p.name)">打开目录</button
                ><button
                  v-if="state.preferences.followedPaths.includes(p.name)"
                  title="只取消关注，保留本机目录和用量记录"
                  @click="removeProject(p.name)"
                >
                  取消关注
                </button>
              </div>
            </section>
            <p v-if="!projects.length" class="muted">
              暂未识别到项目路径；可手动添加关注目录。
            </p></template
          >
          <template v-else-if="section === '预测与风险'"
            ><template v-if="remaining !== null"
              ><div class="metrics risk">
                <div>
                  <label>7 天额度{{ quota.stale ? ' · 上次记录' : '' }}</label><strong>剩余 {{ remaining }}%</strong
                  ><small>{{ quota.label }}</small
                  ><progress :value="remaining" max="100" /><small
                    >重置于
                    {{
                      new Date(snapshot.sevenDayRate!.resetsAt).toLocaleString()
                    }}</small
                  >
                </div>
                <div>
                  <label>预计可用时长</label
                  ><strong>{{
                    hours(prediction?.remainingHours ?? null)
                  }}</strong
                  ><span class="forecast-verdict" :class="{ warning: prediction?.willExhaust }">{{
                    quota.stale ? "等待新采样后更新预测" : prediction?.remainingHours == null
                      ? "继续使用后会形成预测"
                      : prediction.willExhaust
                        ? "可能在重置前耗尽"
                        : "预计可支撑到重置"
                  }}</span
                  ><small
                    >当前平均消耗
                    {{
                      prediction?.percentPerHour == null
                        ? "—"
                        : `${prediction.percentPerHour.toFixed(2)}% / 小时`
                    }}</small
                  >
                </div>
              </div>
              <section class="flat">
                <h2>风险说明</h2>
                <p>{{ health }}</p>
                <p>
                  {{
                    quota.stale ? "当前额度为上次记录，等待新采样后重新计算预测。" : prediction?.windowsUsed.length
                      ? `已使用近 ${prediction.windowsUsed.join(" / ")} 小时的额度变化样本。`
                      : "暂无连续变化样本，使用本周期平均速度。"
                  }}
                </p>
              </section></template
            >
            <div v-else class="empty">
              <Crosshair :size="36" />
              <h2>{{ snapshot.quotaWaitingMessage }}</h2>
              <p v-if="snapshot.sevenDayRate">{{ quota.label }}</p>
              <p>{{ snapshot.accountStatus }}</p>
            </div></template
          >
          <template v-else
            ><section class="flat">
              <div class="section-heading">
                <h2>真实重置历史</h2>
                <button @click="resets" :disabled="resetBusy">
                  {{
                    resetBusy
                      ? "读取中…"
                      : resetLoaded
                        ? "刷新重置历史"
                        : "读取重置历史"
                  }}
                </button>
              </div>
              <p v-if="resetError" class="notice" role="alert">
                {{ resetError }}
              </p>
              <p v-if="resetBusy" class="muted" role="status">正在查询重置历史…</p>
              <p v-else-if="!resetLoaded && !resetError" class="muted">
                点击后使用所选目录的当前登录向 ChatGPT
                查询，仅查询，不消耗重置次数。
              </p>
              <p v-else-if="resetError && resetEvents.length" class="muted">以下为上次成功查询的记录。</p>
              <p v-else-if="!resetError && !resetEvents.length" class="muted">
                过去 30 天没有重置次数记录。
              </p>
              <div
                v-for="event in showAllResets
                  ? resetEvents
                  : resetEvents.slice(0, resetPreview)"
                :key="event.id"
                class="timeline-row"
              >
                <span>{{ resetTitle(event.kind) }}</span
                ><small>{{
                  new Date(event.occurred_at).toLocaleString()
                }}</small>
              </div>
              <button
                v-if="resetEvents.length > resetPreview"
                :aria-expanded="showAllResets"
                @click="showAllResets = !showAllResets"
              >
                {{
                  showAllResets
                    ? "收起"
                    : `更多（剩余 ${resetEvents.length - resetPreview} 条）`
                }}
              </button>
            </section>
            <section v-if="snapshot.rateTimeline.length" class="flat">
              <h2>7 天额度周期时间线</h2>
              <small>根据已采样的周期展示。提前重置无法证明已使用重置卡。</small>
              <div
                v-for="(cycle, index) in snapshot.rateTimeline.slice(0, 8)"
                :key="`${cycle.limitId}-${cycle.resetsAt}`"
                class="cycle-row"
              >
                <div>
                  <b>{{
                    index === 0 ? "当前额度周期" : "已观察到的额度周期"
                  }}</b
                  ><small
                    >最近采样 {{ new Date(cycle.date).toLocaleString() }} · 已用
                    {{ cycle.usedPercent.toFixed(0) }}% · 本机已记录
                    {{ tokens(cycle.tokens) }} Token</small
                  >
                </div>
                <small
                  >重置于 {{ new Date(cycle.resetsAt).toLocaleString() }}</small
                >
              </div>
            </section>
            <section class="flat">
              <div class="filter-row">
                <div class="segments">
                  <button
                    v-for="days in [7, 30]"
                    :key="days"
                    :class="{ active: historyDays === days }"
                    :aria-pressed="historyDays === days"
                    @click="historyDays = days"
                  >
                    近 {{ days }} 天
                  </button>
                </div>
                <select v-model="historyModel" aria-label="历史模型">
                  <option :value="null">全部模型</option>
                  <option v-for="m in modelOptions" :key="m" :value="m">{{ m === '全部模型' ? m + '（名称）' : m }}</option>
                </select>
                <select v-model="historyProject" aria-label="历史项目">
                  <option :value="null">全部项目</option>
                  <option v-for="p in projectOptions" :key="p" :value="p" :title="p">
                    {{ labels.get(p) === '全部项目' ? p + '（项目）' : labels.get(p) }}
                  </option>
                </select>
                <input v-model="filter" type="search" placeholder="搜索项目或模型" aria-label="搜索项目或模型" />
              </div>
              <div class="history-summary" ref="historyTable" tabindex="-1">
                <small aria-live="polite">{{ records.length }} 条 · {{ tokens(recordTotal) }} Token</small>
                <button v-if="historyFiltered" @click="clearFilters">清除筛选</button>
              </div>
              <div class="table-scroll">
                <table>
                  <thead>
                    <tr>
                      <th scope="col">时间</th>
                      <th scope="col">项目</th>
                      <th scope="col">模型</th>
                      <th scope="col">Token</th>
                    </tr>
                  </thead>
                  <tbody>
                    <tr
                      v-for="r in visibleRecords"
                      :key="`${r.date}-${r.project}-${r.model}`"
                    >
                      <td>{{ new Date(r.date).toLocaleString() }}</td>
                      <td :title="r.project">{{ labels.get(r.project) }}</td>
                      <td>{{ r.model }}</td>
                      <td>{{ tokens(r.tokens) }}</td>
                    </tr>
                  </tbody>
                </table>
              </div>
              <p v-if="!records.length" class="muted">没有符合条件的本地记录</p>
              <div v-if="maxPage > 1" class="pagination">
                <button :disabled="page <= 1" @click="goToPage(page - 1)">上一页</button
                ><small>{{ page }} / {{ maxPage }}</small
                ><button
                  :disabled="page >= maxPage"
                  @click="goToPage(page + 1)"
                >
                  下一页
                </button>
              </div>
            </section></template
          >
        </template>
      </main>
    </div>
    <SettingsModal
      v-if="settings"
      :desktop="desktop"
      :accounts="accounts"
      :initial-tab="settingsTab"
      :initial-provider="settingsProvider"
      @api-saved="provider => { if (apiProvider === provider) accounts.load(provider, true); }"
      @close="settings = false"
    />
    <Modal v-if="receipt" title="周用量小票" :locked="receiptBusy" @close="!receiptBusy && closeReceipt()">
      <p class="receipt-total">{{ receiptSummary }}</p>
      <div class="receipt-scroll">
        <img :src="receipt" alt="纯白周用量小票预览" />
      </div>
      <p v-if="receiptError" class="notice" role="alert">{{ receiptError }}</p>
      <button class="primary full-width" :disabled="receiptBusy" @click="exportReceipt">
        {{ receiptBusy ? "保存中…" : "保存 PNG…" }}
      </button></Modal
    >
    <Modal
      v-if="selectedProject"
      :title="labels.get(selectedProject.name) ?? selectedProject.name"
      wide
      @close="selectedPath = null"
      ><p class="path selectable">{{ selectedProject.name }}</p>
      <p class="muted">{{ projectPeriods[selectedPeriod] }} · 本机用量
        <span v-if="projectRecords.length > 100"> · 仅显示最近 100 条记录</span>
      </p>
      <div class="actions">
        <button @click="copy(selectedProject.name)">复制路径</button
        ><button @click="openProject(selectedProject.name)">打开目录</button>
      </div>
      <div class="metrics compact">
        <div>
          <label>Token</label
          ><strong>{{ tokens(selectedProject.tokens) }}</strong>
        </div>
        <div>
          <label>会话</label><strong>{{ selectedProject.sessions }}</strong>
        </div>
        <div>
          <label>记录</label><strong>{{ projectRecords.length }}</strong>
        </div>
      </div>
      <p v-if="!projectRecords.length" class="muted">所选时间范围内暂无记录</p>
      <div v-else class="table-scroll">
        <table>
          <thead>
            <tr>
              <th scope="col">时间</th>
              <th scope="col">模型</th>
              <th scope="col">Token</th>
            </tr>
          </thead>
          <tbody>
            <tr
              v-for="r in projectRecords.slice(0, 100)"
              :key="`${r.date}-${r.model}`"
            >
              <td>{{ new Date(r.date).toLocaleString() }}</td>
              <td>{{ r.model }}</td>
              <td>{{ exact(r.tokens) }}</td>
            </tr>
          </tbody>
        </table>
      </div></Modal>
    <div v-if="actionMessage" class="feedback" role="status">{{ actionMessage }}</div>
  </div>
</template>
