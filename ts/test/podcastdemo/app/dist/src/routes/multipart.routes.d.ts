import type { FastifyInstance } from 'fastify';
import { type AppContext } from '../context.js';
import type { Storage } from '../storage.js';
export default function multipartRoutes(ctx: AppContext, storage: Storage): (fastify: FastifyInstance) => Promise<void>;
