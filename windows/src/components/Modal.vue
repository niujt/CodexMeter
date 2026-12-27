<script setup lang="ts">
import { onMounted, onUnmounted, ref } from "vue";
import { X } from "@lucide/vue";

const props = defineProps<{ title: string; wide?: boolean; locked?: boolean }>();
const emit = defineEmits<{ close: [] }>();
const element = ref<HTMLElement>();
let previous: Element | null = null;
const background: HTMLElement[] = [];

function key(event: KeyboardEvent) {
  if (!element.value || event.isComposing) return;
  if (event.key === "Escape") {
    event.preventDefault();
    event.stopPropagation();
    if (!props.locked) emit("close");
    return;
  }
  if (event.key !== "Tab") return;
  const nodes = Array.from(element.value.querySelectorAll<HTMLElement>(
    "button, input, select, textarea, a[href], [tabindex]",
  )).filter((node) => node.tabIndex >= 0 && !node.matches(":disabled") && node.getClientRects().length);
  const index = nodes.findIndex((node) => node === document.activeElement);
  if (index === -1 || (event.shiftKey ? index === 0 : index === nodes.length - 1)) {
    event.preventDefault();
    (nodes[event.shiftKey ? nodes.length - 1 : 0] ?? element.value).focus();
  }
}
onMounted(() => {
  previous = document.activeElement;
  const backdrop = element.value?.parentElement;
  for (const node of Array.from(backdrop?.parentElement?.children ?? [])) {
    if (node !== backdrop && node instanceof HTMLElement && !node.inert) {
      background.push(node);
      node.inert = true;
    }
  }
  document.addEventListener("keydown", key, true);
  element.value?.focus();
});
onUnmounted(() => {
  document.removeEventListener("keydown", key, true);
  for (const node of background) node.inert = false;
  if (previous instanceof HTMLElement && previous.isConnected) previous.focus({ preventScroll: true });
});
</script>
<template>
  <div class="modal-backdrop" @click.self="!locked && emit('close')">
    <section
      ref="element"
      class="modal"
      :class="{ wide }"
      role="dialog"
      aria-modal="true"
      :aria-label="title"
      tabindex="-1"
    >
      <div class="section-heading">
        <h2>{{ title }}</h2>
        <button :disabled="locked" @click="emit('close')" :aria-label="'关闭' + title">
          <X :size="18" />
        </button>
      </div>
      <slot />
    </section>
  </div>
</template>
