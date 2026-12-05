// ESLint flat config. typescript-eslint runs against TypeScript 6 (its JS API; the "typescript"
// dependency), while the type gate is TypeScript 7 (the "typescript-native" alias, `pnpm run typecheck`).
import js from "@eslint/js";
import { defineConfig } from "eslint/config";
import tseslint from "typescript-eslint";

const ioModules = ["node:*", "fs", "net", "http", "https", "child_process", "pino", "zod"];

export default defineConfig(
  { ignores: ["node_modules/**", "coverage/**"] },
  js.configs.recommended,
  tseslint.configs.strictTypeChecked,
  tseslint.configs.stylisticTypeChecked,
  {
    languageOptions: {
      parserOptions: { projectService: true, tsconfigRootDir: import.meta.dirname },
    },
    rules: {
      "@typescript-eslint/consistent-type-assertions": ["error", { assertionStyle: "never" }],
      "@typescript-eslint/consistent-type-imports": "error",
      "@typescript-eslint/no-floating-promises": "error",
      "@typescript-eslint/no-misused-promises": "error",
      "@typescript-eslint/switch-exhaustiveness-check": "error",
      "@typescript-eslint/restrict-template-expressions": ["error", { allowNumber: true }],
      "no-eval": "error",
      "no-implied-eval": "error",
      "no-new-func": "error",
      "no-restricted-globals": ["error", "fetch"],
    },
  },
  {
    // Config files are plain JS: no type information.
    files: ["**/*.{mjs,cjs}"],
    extends: [tseslint.configs.disableTypeChecked],
    languageOptions: {
      globals: {
        module: "readonly",
        console: "readonly",
        process: "readonly",
        setTimeout: "readonly",
        fetch: "readonly",
      },
    },
    rules: { "no-restricted-globals": "off" },
  },
  {
    // The pure core: no I/O modules, no clock, no randomness, no environment.
    files: ["src/domain/**/*.ts", "src/app/**/*.ts"],
    rules: {
      "no-restricted-imports": ["error", { patterns: ioModules }],
      "no-restricted-properties": [
        "error",
        { object: "Math", property: "random", message: "inject an IdGenerator" },
        { object: "Date", property: "now", message: "inject a Clock" },
        {
          object: "process",
          property: "env",
          message: "config is read in platform/config.ts only",
        },
      ],
      "no-restricted-syntax": [
        "error",
        { selector: "NewExpression[callee.name='Date']", message: "inject a Clock" },
      ],
    },
  },
  {
    // Tests may assert with the compiler's own types and build deliberately malformed input.
    files: ["tests/**/*.ts"],
    rules: { "@typescript-eslint/no-non-null-assertion": "off", "no-restricted-globals": "off" },
  },
);
