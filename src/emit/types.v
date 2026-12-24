module emit

import ast
import diag
import mem
import module as tsmod

// ============================================================================
// EmitFlags (matching TS7 internal/printer/emitflags.go)
// ============================================================================

pub type EmitFlags = u32

pub const ef_none = EmitFlags(0)
pub const ef_single_line = EmitFlags(1) << 0
pub const ef_multi_line = EmitFlags(1) << 1
pub const ef_no_leading_source_map = EmitFlags(1) << 2
pub const ef_no_trailing_source_map = EmitFlags(1) << 3
pub const ef_no_nested_source_maps = EmitFlags(1) << 4
pub const ef_no_token_leading_source_maps = EmitFlags(1) << 5
pub const ef_no_token_trailing_source_maps = EmitFlags(1) << 6
pub const ef_no_leading_comments = EmitFlags(1) << 7
pub const ef_no_trailing_comments = EmitFlags(1) << 8
pub const ef_no_nested_comments = EmitFlags(1) << 9
pub const ef_helper_name = EmitFlags(1) << 10
pub const ef_export_name = EmitFlags(1) << 11
pub const ef_local_name = EmitFlags(1) << 12
pub const ef_indented = EmitFlags(1) << 13
pub const ef_no_indentation = EmitFlags(1) << 14
pub const ef_reuse_temp_variable_scope = EmitFlags(1) << 15
pub const ef_custom_prologue = EmitFlags(1) << 16
pub const ef_no_ascii_escaping = EmitFlags(1) << 17
pub const ef_external_helpers = EmitFlags(1) << 18
pub const ef_start_on_new_line = EmitFlags(1) << 19
pub const ef_indirect_call = EmitFlags(1) << 20
pub const ef_async_function_body = EmitFlags(1) << 21
pub const ef_no_lexical_arguments = EmitFlags(1) << 22
pub const ef_transform_private_static_elements = EmitFlags(1) << 23
pub const ef_no_lexical_this = EmitFlags(1) << 24

pub const ef_no_source_map = ef_no_leading_source_map | ef_no_trailing_source_map
pub const ef_no_token_source_maps = ef_no_token_leading_source_maps | ef_no_token_trailing_source_maps
pub const ef_no_comments = ef_no_leading_comments | ef_no_trailing_comments

// ============================================================================
// Generated Identifier Flags & Info
// ============================================================================

pub type GeneratedIdentifierFlags = u32

pub const gif_none = GeneratedIdentifierFlags(0)
pub const gif_auto = GeneratedIdentifierFlags(1) << 0
pub const gif_loop = GeneratedIdentifierFlags(1) << 1
pub const gif_unique = GeneratedIdentifierFlags(1) << 2
pub const gif_node = GeneratedIdentifierFlags(1) << 3
pub const gif_reserved_in_nested_scopes = GeneratedIdentifierFlags(1) << 4
pub const gif_optimistic = GeneratedIdentifierFlags(1) << 5
pub const gif_file_level = GeneratedIdentifierFlags(1) << 6
pub const gif_allow_name_substitution = GeneratedIdentifierFlags(1) << 7

pub struct AutoGenerateInfo {
pub mut:
	flags  GeneratedIdentifierFlags
	id     u32
	prefix string
	suffix string
	node   mem.NodeId
}

// ============================================================================
// Synthesized Comments & Per-Node Emit Metadata
// ============================================================================

pub struct SynthesizedComment {
pub:
	kind                  ast.SyntaxKind
	pos                   i32 = -1
	end                   i32 = -1
	has_trailing_new_line bool
	has_leading_new_line  bool
	text                  string
}

pub struct EmitNodeMeta {
pub mut:
	original              mem.NodeId
	most_original         mem.NodeId
	emit_flags            EmitFlags
	source_map_range      ast.TextRange = ast.TextRange{
		pos: -1
		end: -1
	}
	has_source_map_range  bool
	comment_range         ast.TextRange = ast.TextRange{
		pos: -1
		end: -1
	}
	has_comment_range     bool
	leading_comments      []SynthesizedComment
	trailing_comments     []SynthesizedComment
	auto_gen              ?AutoGenerateInfo
	temp_vars             []mem.NodeId
	hoisted_vars          []mem.NodeId
	hoisted_funcs         []mem.NodeId
	export_container_name string
	referenced_import     mem.NodeId
	helper_name           string
	raw_verbatim_text     string
}

// ============================================================================
// Emit Helpers (TypeScript runtime helper catalog)
// ============================================================================

pub struct EmitHelper {
pub:
	name         string
	scoped       bool
	priority     int
	dependencies []string
	text         string
}

// get_emit_helper implements the emit get emit helper operation.
pub fn get_emit_helper(name string) ?EmitHelper {
	return match name {
		'__extends' {
			EmitHelper{
				name:     '__extends'
				scoped:   false
				priority: 0
				text:     'var __extends = (this && this.__extends) || (function () {\n    var extendStatics = function (d, b) {\n        extendStatics = Object.setPrototypeOf ||\n            ({ __proto__: [] } instanceof Array && function (d, b) { d.__proto__ = b; }) ||\n            function (d, b) { for (var p in b) if (Object.prototype.hasOwnProperty.call(b, p)) d[p] = b[p]; };\n        return extendStatics(d, b);\n    };\n    return function (d, b) {\n        if (typeof b !== "function" && b !== null)\n            throw new TypeError("Class extends value " + String(b) + " is not a constructor or null");\n        extendStatics(d, b);\n        function __() { this.constructor = d; }\n        d.prototype = b === null ? Object.create(b) : (__.prototype = b.prototype, new __());\n    };\n})();'
			}
		}
		'__assign' {
			EmitHelper{
				name:     '__assign'
				scoped:   false
				priority: 1
				text:     'var __assign = (this && this.__assign) || function () {\n    __assign = Object.assign || function(t) {\n        for (var s, i = 1, n = arguments.length; i < n; i++) {\n            s = arguments[i];\n            for (var p in s) if (Object.prototype.hasOwnProperty.call(s, p))\n                t[p] = s[p];\n        }\n        return t;\n    };\n    return __assign.apply(this, arguments);\n};'
			}
		}
		'__rest' {
			EmitHelper{
				name:     '__rest'
				scoped:   false
				priority: 2
				text:     'var __rest = (this && this.__rest) || function (s, e) {\n    var t = {};\n    for (var p in s) if (Object.prototype.hasOwnProperty.call(s, p) && e.indexOf(p) < 0)\n        t[p] = s[p];\n    if (s != null && typeof Object.getOwnPropertySymbols === "function")\n        for (var i = 0, p = Object.getOwnPropertySymbols(s); i < p.length; i++) {\n            if (e.indexOf(p[i]) < 0 && Object.prototype.propertyIsEnumerable.call(s, p[i]))\n                t[p[i]] = s[p[i]];\n        }\n    return t;\n};'
			}
		}
		'__decorate' {
			EmitHelper{
				name:     '__decorate'
				scoped:   false
				priority: 3
				text:     'var __decorate = (this && this.__decorate) || function (decorators, target, key, desc) {\n    var c = arguments.length, r = c < 3 ? target : desc === null ? desc = Object.getOwnPropertyDescriptor(target, key) : desc, d;\n    if (typeof Reflect === "object" && typeof Reflect.decorate === "function") r = Reflect.decorate(decorators, target, key, desc);\n    else for (var i = decorators.length - 1; i >= 0; i--) if (d = decorators[i]) r = (c < 3 ? d(r) : c > 3 ? d(target, key, r) : d(target, key)) || r;\n    return c > 3 && r && Object.defineProperty(target, key, r), r;\n};'
			}
		}
		'__param' {
			EmitHelper{
				name:     '__param'
				scoped:   false
				priority: 4
				text:     'var __param = (this && this.__param) || function (paramIndex, decorator) {\n    return function (target, key) { decorator(target, key, paramIndex); }\n};'
			}
		}
		'__metadata' {
			EmitHelper{
				name:     '__metadata'
				scoped:   false
				priority: 5
				text:     'var __metadata = (this && this.__metadata) || function (k, v) {\n    if (typeof Reflect === "object" && typeof Reflect.metadata === "function") return Reflect.metadata(k, v);\n};'
			}
		}
		'__awaiter' {
			EmitHelper{
				name:     '__awaiter'
				scoped:   false
				priority: 6
				text:     'var __awaiter = (this && this.__awaiter) || function (thisArg, _arguments, P, generator) {\n    function adopt(value) { return value instanceof P ? value : new P(function (resolve) { resolve(value); }); }\n    return new (P || (P = Promise))(function (resolve, reject) {\n        function fulfilled(value) { try { step(generator.next(value)); } catch (e) { reject(e); } }\n        function rejected(value) { try { step(generator["throw"](value)); } catch (e) { reject(e); } }\n        function step(result) { result.done ? resolve(result.value) : adopt(result.value).then(fulfilled, rejected); }\n        step((generator = generator.apply(thisArg, _arguments || [])).next());\n    });\n};'
			}
		}
		'__generator' {
			EmitHelper{
				name:     '__generator'
				scoped:   false
				priority: 7
				text:     'var __generator = (this && this.__generator) || function (thisArg, body) {\n    var _ = { label: 0, sent: function() { if (t[0] & 1) throw t[1]; return t[1]; }, trys: [], ops: [] }, f, y, t, g = Object.create((typeof Iterator === "function" ? Iterator : Object).prototype);\n    return g.next = verb(0), g["throw"] = verb(1), g["return"] = verb(2), typeof Symbol === "function" && (g[Symbol.iterator] = function() { return this; }), g;\n    function verb(n) { return function (v) { return step([n, v]); }; }\n    function step(op) {\n        if (f) throw new TypeError("Generator is already executing.");\n        while (g && (g = 0, op[0] && (_ = 0)), _) try {\n            if (f = 1, y && (t = op[0] & 2 ? y["return"] : op[0] ? y["throw"] || ((t = y["return"]) && t.call(y), 0) : y.next) && !(t = t.call(y, op[1])).done) return t;\n            if (y = 0, t) op = [op[0] & 2, t.value];\n            switch (op[0]) {\n                case 0: case 1: t = op; break;\n                case 4: _.label++; return { value: op[1], done: false };\n                case 5: _.label++; y = op[1]; op = [0]; continue;\n                case 7: op = _.ops.pop(); _.trys.pop(); continue;\n                default:\n                    if (!(t = _.trys, t = t.length > 0 && t[t.length - 1]) && (op[0] === 6 || op[0] === 2)) { _ = 0; continue; }\n                    if (op[0] === 3 && (!t || (op[1] > t[0] && op[1] < t[3]))) { _.label = op[1]; break; }\n                    if (op[0] === 6 && _.label < t[1]) { _.label = t[1]; t = op; break; }\n                    if (t && _.label < t[2]) { _.label = t[2]; _.ops.push(op); break; }\n                    if (t[2]) _.ops.pop();\n                    _.trys.pop(); continue;\n            }\n            op = body.call(thisArg, _);\n        } catch (e) { op = [6, e]; y = 0; } finally { f = t = 0; }\n        if (op[0] & 5) throw op[1]; return { value: op[0] ? op[1] : void 0, done: true };\n    }\n};'
			}
		}
		'__exportStar' {
			EmitHelper{
				name:         '__exportStar'
				scoped:       false
				priority:     8
				text:         'var __exportStar = (this && this.__exportStar) || function(m, exports) {\n    for (var p in m) if (p !== "default" && !Object.prototype.hasOwnProperty.call(exports, p)) __createBinding(exports, m, p);\n};'
				dependencies: ['__createBinding']
			}
		}
		'__createBinding' {
			EmitHelper{
				name:     '__createBinding'
				scoped:   false
				priority: 9
				text:     'var __createBinding = (this && this.__createBinding) || (Object.create ? (function(o, m, k, k2) {\n    if (k2 === undefined) k2 = k;\n    var desc = Object.getOwnPropertyDescriptor(m, k);\n    if (!desc || ("get" in desc ? !m.__esModule : desc.writable || desc.configurable)) {\n      desc = { enumerable: true, get: function() { return m[k]; } };\n    }\n    Object.defineProperty(o, k2, desc);\n}) : (function(o, m, k, k2) {\n    if (k2 === undefined) k2 = k;\n    o[k2] = m[k];\n}));'
			}
		}
		'__values' {
			EmitHelper{
				name:     '__values'
				scoped:   false
				priority: 10
				text:     'var __values = (this && this.__values) || function(o) {\n    var s = typeof Symbol === "function" && Symbol.iterator, m = s && o[s], i = 0;\n    if (m) return m.call(o);\n    if (o && typeof o.length === "number") return {\n        next: function () {\n            if (o && i >= o.length) o = void 0;\n            return { value: o && o[i++], done: !o };\n        }\n    };\n    throw new TypeError(s ? "Object is not iterable." : "Symbol.iterator is not defined.");\n};'
			}
		}
		'__spreadArray' {
			EmitHelper{
				name:     '__spreadArray'
				scoped:   false
				priority: 11
				text:     'var __spreadArray = (this && this.__spreadArray) || function (to, from, pack) {\n    if (pack || arguments.length === 2) for (var i = 0, l = from.length, ar; i < l; i++) {\n        if (ar || !(i in from)) {\n            if (!ar) ar = Array.prototype.slice.call(from, 0, i);\n            ar[i] = from[i];\n        }\n    }\n    return to.concat(ar || Array.prototype.slice.call(from));\n};'
			}
		}
		'__importDefault' {
			EmitHelper{
				name:     '__importDefault'
				scoped:   false
				priority: 12
				text:     'var __importDefault = (this && this.__importDefault) || function (mod) {\n    return (mod && mod.__esModule) ? mod : { "default": mod };\n};'
			}
		}
		'__importStar' {
			EmitHelper{
				name:         '__importStar'
				scoped:       false
				priority:     13
				dependencies: ['__createBinding', '__setModuleDefault']
				text:         'var __importStar = (this && this.__importStar) || (function () {\n    var ownKeys = function(o) {\n        ownKeys = Object.getOwnPropertyNames || function (o) {\n            var ar = [];\n            for (var k in o) if (Object.prototype.hasOwnProperty.call(o, k)) ar[ar.length] = k;\n            return ar;\n        };\n        return ownKeys(o);\n    };\n    return function (mod) {\n        if (mod && mod.__esModule) return mod;\n        var result = {};\n        if (mod != null) for (var k = ownKeys(mod), i = 0; i < k.length; i++) if (k[i] !== "default") __createBinding(result, mod, k[i]);\n        __setModuleDefault(result, mod);\n        return result;\n    };\n})();'
			}
		}
		'__setModuleDefault' {
			EmitHelper{
				name:     '__setModuleDefault'
				scoped:   false
				priority: 14
				text:     'var __setModuleDefault = (this && this.__setModuleDefault) || (Object.create ? (function(o, v) {\n    Object.defineProperty(o, "default", { enumerable: true, value: v });\n}) : function(o, v) {\n    o["default"] = v;\n});'
			}
		}
		'__addDisposableResource' {
			EmitHelper{
				name:     '__addDisposableResource'
				scoped:   false
				priority: 15
				text:     'var __addDisposableResource = (this && this.__addDisposableResource) || function (env, value, async) {\n    if (value !== null && value !== void 0) {\n        if (typeof value !== "object" && typeof value !== "function") throw new TypeError("Object expected.");\n        var dispose, inner;\n        if (async) {\n            if (!Symbol.asyncDispose) throw new TypeError("Symbol.asyncDispose is not defined.");\n            dispose = value[Symbol.asyncDispose];\n        }\n        if (dispose === void 0) {\n            if (!Symbol.dispose) throw new TypeError("Symbol.dispose is not defined.");\n            dispose = value[Symbol.dispose];\n            if (async) inner = dispose;\n        }\n        if (typeof dispose !== "function") throw new TypeError("Object not disposable.");\n        if (inner) dispose = function() { try { inner.call(this); } catch (e) { return Promise.reject(e); } };\n        env.stack.push({ value: value, dispose: dispose, async: async });\n    }\n    else if (async) {\n        env.stack.push({ async: true });\n    }\n    return value;\n};'
			}
		}
		'__disposeResources' {
			EmitHelper{
				name:     '__disposeResources'
				scoped:   false
				priority: 16
				text:     'var __disposeResources = (this && this.__disposeResources) || (function (SuppressedError) {\n    return function (env) {\n        function fail(e) {\n            env.error = env.hasError ? new SuppressedError(e, env.error, "An error was suppressed during disposal.") : e;\n            env.hasError = true;\n        }\n        var r, s = 0;\n        function next() {\n            while (r = env.stack.pop()) {\n                try {\n                    if (!r.async && s === 1) return s = 0, env.stack.push(r), Promise.resolve().then(next);\n                    if (r.dispose) {\n                        var result = r.dispose.call(r.value);\n                        if (r.async) return s |= 2, Promise.resolve(result).then(next, function(e) { fail(e); return next(); });\n                    }\n                    else s |= 1;\n                }\n                catch (e) { fail(e); }\n            }\n            if (s === 1) return env.hasError ? Promise.reject(env.error) : Promise.resolve();\n            if (env.hasError) throw env.error;\n        }\n        return next();\n    };\n})(typeof SuppressedError === "function" ? SuppressedError : function (error, suppressed, message) {\n    var e = new Error(message);\n    return e.name = "SuppressedError", e.error = error, e.suppressed = suppressed, e;\n});'
			}
		}
		'__esDecorate' {
			EmitHelper{
				name:     '__esDecorate'
				scoped:   false
				priority: 17
				text:     'var __esDecorate = (this && this.__esDecorate) || function (ctor, descriptorIn, decorators, contextIn, initializers, extraInitializers) {\n    function accept(f) { if (f !== void 0 && typeof f !== "function") throw new TypeError("Function expected"); return f; }\n    var kind = contextIn.kind, key = kind === "getter" ? "get" : kind === "setter" ? "set" : "value";\n    var target = !descriptorIn && ctor ? contextIn["static"] ? ctor : ctor.prototype : null;\n    var descriptor = descriptorIn || (target ? Object.getOwnPropertyDescriptor(target, contextIn.name) : {});\n    var _, done = false;\n    for (var i = decorators.length - 1; i >= 0; i--) {\n        var context = {};\n        for (var p in contextIn) context[p] = p === "access" ? {} : contextIn[p];\n        for (var p in contextIn.access) context.access[p] = contextIn.access[p];\n        context.addInitializer = function (f) { if (done) throw new TypeError("Cannot add initializers after decoration"); extraInitializers.push(accept(f || null)); };\n        var result = (0, decorators[i])(kind === "accessor" ? { get: descriptor.get, set: descriptor.set } : descriptor[key], context);\n        if (kind === "accessor") {\n            if (result === void 0) continue;\n            if (result === null || typeof result !== "object") throw new TypeError("Object expected");\n            if (_ = accept(result.get)) descriptor.get = _;\n            if (_ = accept(result.set)) descriptor.set = _;\n            if (_ = accept(result.init)) initializers.unshift(_);\n        }\n        else if (_ = accept(result)) {\n            if (kind === "field") initializers.unshift(_);\n            else descriptor[key] = _;\n        }\n    }\n    if (target) Object.defineProperty(target, contextIn.name, descriptor);\n    done = true;\n};'
			}
		}
		'__runInitializers' {
			EmitHelper{
				name:     '__runInitializers'
				scoped:   false
				priority: 18
				text:     'var __runInitializers = (this && this.__runInitializers) || function (thisArg, initializers, value) {\n    var useValue = arguments.length > 2;\n    for (var i = 0; i < initializers.length; i++) {\n        value = useValue ? initializers[i].call(thisArg, value) : initializers[i].call(thisArg);\n    }\n    return useValue ? value : void 0;\n};'
			}
		}
		'__propKey' {
			EmitHelper{
				name:     '__propKey'
				scoped:   false
				priority: 19
				text:     'var __propKey = (this && this.__propKey) || function (x) {\n    return typeof x === "symbol" ? x : "".concat(x);\n};'
			}
		}
		'__setFunctionName' {
			EmitHelper{
				name:     '__setFunctionName'
				scoped:   false
				priority: 20
				text:     'var __setFunctionName = (this && this.__setFunctionName) || function (f, name, prefix) {\n    if (typeof name === "symbol") name = name.description ? "[".concat(name.description, "]") : "";\n    return Object.defineProperty(f, "name", { configurable: true, value: prefix ? "".concat(prefix, " ", name) : name });\n};'
			}
		}
		else { none }
	}
}

// ============================================================================
// Output Paths, Emitted Files & Printer Options
// ============================================================================

pub enum EmitOnly as u8 {
	all               = 0
	js                = 1
	dts               = 2
	builder_signature = 3
}

pub struct OutputPaths {
pub mut:
	js_file_path              string
	source_map_file_path      string
	declaration_file_path     string
	declaration_map_file_path string
	build_info_path           string
}

pub struct SourceMapEmitResult {
pub:
	input_source_file_names []string
	source_map_file         string
	source_map_text         string
}

pub struct EmittedFile {
pub:
	file_name string
	text      string
	write_bom bool
}

pub struct EmitResult {
pub mut:
	emit_skipped  bool
	diagnostics   []diag.Diagnostic
	emitted_files []EmittedFile
	source_maps   []SourceMapEmitResult
	paths         OutputPaths
}

pub struct PrinterOptions {
pub mut:
	remove_comments                 bool
	new_line                        tsmod.NewLineKind = .lf
	no_emit_helpers                 bool
	import_helpers                  bool
	omit_trailing_semicolon         bool
	preserve_source_newlines        bool
	terminate_unterminated_literals bool
	source_map                      bool
	inline_source_map               bool
	inline_sources                  bool
	declaration_map                 bool
	source_root                     string
	map_root                        string
	write_byte_order_mark           bool
}

// printer_options_from_compiler_options implements the emit printer options from compiler options operation.
pub fn printer_options_from_compiler_options(opts &tsmod.CompilerOptions) PrinterOptions {
	return PrinterOptions{
		remove_comments:       opts.remove_comments.is_true()
		new_line:              if opts.new_line == .crlf {
			tsmod.NewLineKind.crlf
		} else {
			tsmod.NewLineKind.lf
		}
		no_emit_helpers:       opts.no_emit_helpers.is_true()
		import_helpers:        opts.import_helpers.is_true()
		source_map:            opts.source_map.is_true()
		inline_source_map:     opts.inline_source_map.is_true()
		inline_sources:        opts.inline_sources.is_true()
		declaration_map:       opts.declaration_map.is_true()
		source_root:           opts.source_root
		map_root:              opts.map_root
		write_byte_order_mark: opts.emit_bom.is_true()
	}
}
