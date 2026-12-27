<script setup lang="ts">
import { computed, ref, watch } from "vue";
import { exact, tokens } from "../types";

const props = defineProps<{
  days: { date: string; tokens: number | null }[];
  hourly?: boolean;
}>();
const peak = computed(() => Math.max(1, ...props.days.map((d) => d.tokens ?? 0)));
const selected = ref<number | null>(null);
const point = computed(() => selected.value === null ? null : props.days[selected.value]);
const valueText = computed(() => {
  if (!point.value) return "";
  const time = props.hourly ? new Date(point.value.date).toLocaleString("zh-CN", {
    month: "numeric", day: "numeric", hour: "2-digit", minute: "2-digit", hourCycle: "h23", timeZoneName: "short",
  }) : point.value.date;
  return time + " · " + (point.value.tokens === null ? "未记录增量" : exact(point.value.tokens) + " Token");
});
function move(offset: number) {
  const end = props.days.length - 1;
  selected.value = selected.value === null ? (offset < 0 ? end : 0)
    : Math.min(end, Math.max(0, selected.value + offset));
}
function tick(date: string) {
  return props.hourly ? new Date(date).toLocaleTimeString("zh-CN", {
    hour: "2-digit", minute: "2-digit", hourCycle: "h23",
  }) : date.slice(5).replace("-", "/");
}
watch(() => props.days, () => { selected.value = null; });
</script>
<template>
  <div class="trend">
    <div
      class="chart"
      :class="{ hourly }"
      :tabindex="days.length ? 0 : -1"
      role="group"
      :aria-label="(hourly ? '近 24 小时' : '近 7 天') + ' Token 趋势，使用左右方向键查看各时段用量'"
      @focus="selected = days.length - 1"
      @blur="selected = null"
      @mouseleave="selected = null"
      @keydown.left.prevent="move(-1)"
      @keydown.right.prevent="move(1)"
      @keydown.home.prevent="selected = 0"
      @keydown.end.prevent="selected = days.length - 1"
      @keydown.esc="selected = null"
    >
      <div
        v-for="(day, index) in days"
        :key="day.date"
        class="bar-column"
        :class="{ highlighted: selected === index, missing: day.tokens === null }"
        @mouseenter="selected = index"
        @click="selected = index"
      >
        <span v-if="!hourly">{{ day.tokens === null ? '—' : tokens(day.tokens) }}</span>
        <div class="bar-space">
          <div class="bar" :style="{ height: Math.max(1, ((day.tokens ?? 0) / peak) * 100) + '%' }"></div>
        </div>
        <span v-if="!hourly">{{ tick(day.date) }}</span>
      </div>
    </div>
    <div v-if="hourly" class="hour-labels" aria-hidden="true"
         :style="{ gridTemplateColumns: 'repeat(' + days.length + ', minmax(0, 1fr))' }">
      <template v-for="(day, index) in days" :key="day.date">
        <span v-if="index % 3 === 1" :style="{ gridColumn: index + ' / span 3' }">
          {{ tick(day.date) }}
        </span>
      </template>
    </div>
    <div class="chart-readout" role="status">
      {{ valueText || (hourly ? "含当前小时 · 虚线表示未记录增量" : "移入图表或使用左右方向键查看明细") }}
    </div>
  </div>
</template>
