<script setup lang="ts">
import { ref, watch, computed, nextTick, onUnmounted } from "vue";
import { importedKey, type ApiAccounts, type ApiProvider } from "../apiAccounts";
const props = defineProps<{accounts: ApiAccounts; initialProvider?: ApiProvider}>();
const emit = defineEmits<{saved: [provider: ApiProvider]}>();
const provider = ref<ApiProvider>(props.initialProvider ?? "openai");
const keyText = ref("");
const saving = ref(false);
const keyField = ref<HTMLInputElement>();
const fileInput = ref<HTMLInputElement>();
const feedback = ref("");
const importError = ref("");
let importTicket = 0;
onUnmounted(() => { importTicket++; });
const state = computed(() => props.accounts.states[provider.value]);
watch(provider, (value) => {
  importTicket++;
  keyText.value = "";
  feedback.value = "";
  importError.value = "";
  void props.accounts.status(value);
}, { immediate: true });
function editing() {
  importTicket++;
  feedback.value = "";
  importError.value = "";
}
async function save() {
  const text = keyText.value.trim();
  if (saving.value || !text) return;
  editing();
  const selected = provider.value;
  saving.value = true;
  try {
    if (await props.accounts.save(selected, text)) {
      keyText.value = "";
      feedback.value = "密钥已保存到 Windows 凭据管理器。";
      emit("saved", selected);
    } else { feedback.value = ""; }
  } finally {
    saving.value = false;
    await nextTick();
    keyField.value?.focus({ preventScroll: true });
  }
}
async function importKey(event: Event) {
  const input = event.target as HTMLInputElement;
  const file = input.files?.[0];
  if (!file || saving.value) return;
  editing();
  const ticket = importTicket;
  keyText.value = "";
  input.value = "";
  try {
    if (file.size > 16_384) throw new Error("密钥文件不能超过 16 KB。");
    const result = importedKey(await file.arrayBuffer());
    if (ticket !== importTicket) return;
    keyText.value = result;
    feedback.value = "密钥已填入，尚未保存。请确认服务商后点击保存。";
  } catch (error) {
    if (ticket !== importTicket) return;
    importError.value = error instanceof Error && error.constructor === Error
      ? error.message : "无法读取密钥文件，请选择 UTF-8 文本。";
  }
  keyField.value?.focus({ preventScroll: true });
}
</script>
<template>
  <div class="setting-line"><label for="api-provider">服务商</label><select id="api-provider" v-model="provider" :disabled="saving"><option value="openai">OpenAI</option><option value="deepseek">DeepSeek</option></select></div>
  <h3>{{ provider === 'openai' ? 'OpenAI 官方 API' : 'DeepSeek 官方 API' }}</h3>
  <div class="settings-group">
    <p class="muted">{{ provider === 'openai' ? 'https://api.openai.com/v1' : 'https://api.deepseek.com' }}</p>
    <p>{{ state.configured ? '密钥已独立保存到 Windows 凭据管理器' : '尚未配置密钥' }}</p>
    <label for="api-key">{{ provider === 'openai' ? 'Admin API Key' : 'DeepSeek API Key' }}</label>
    <input ref="keyField" @input="editing" id="api-key" type="password" v-model="keyText" autocomplete="off" spellcheck="false" maxlength="2048" :disabled="saving" placeholder="输入对应服务商的新密钥以保存或替换" />
    <div class="actions wrap">
      <button class="primary" @click="save()" :disabled="!keyText.trim() || saving">保存到凭据管理器</button>
      <button @click="fileInput?.click()" :disabled="saving">从文件导入…</button>
      <input ref="fileInput" type="file" accept=".txt,text/plain" @change="importKey" hidden aria-label="导入密钥文件" />
    </div>
    <small>导入仅填入密钥。点击保存后才会写入 Windows 凭据管理器。只向对应官方接口发送只读查询，不调用模型。</small>
    <p v-if="importError" class="notice" role="alert">{{ importError }}</p>
    <p v-if="feedback" role="status">{{ feedback }}</p>
    <p v-if="state.error" class="notice" role="alert">{{ state.error }}</p>
  </div>
  <h3>查询范围</h3>
  <div class="settings-group">
    <p v-if="provider === 'openai'">组织费用与用量需要 api.usage.read；月度消费上限需要 api.management.read。请使用 Admin API Key。充值余额以官方账单页为准。</p>
    <p v-else>普通 DeepSeek API Key 可查询总可用余额、充值余额和未过期赠金。人民币与美元分别展示。</p>
    <small>进入对应页面时查询，5 分钟内复用内存结果；手动刷新立即查询。密钥不会写入偏好、统计缓存或安装包。</small>
    <button @click="accounts.openConsole(provider)">打开官方控制台</button>
  </div>
</template>
