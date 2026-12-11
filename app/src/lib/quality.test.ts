import { describe, expect, it } from 'vitest';
import {
	badge,
	chipDetail,
	chipLabel,
	choiceBitrateLabel,
	choiceDescription,
	codecMime,
	dataPerHourLabel,
	detail,
	fromStream,
	lowerTier,
	megabytesPerHour,
	migrateQuality,
	networkOf,
	qualityIcon,
	reason,
	resolveTier,
	sampleRateLabel
} from './quality';

describe('resolveTier', () => {
	it('maps Auto per network', () => {
		expect(resolveTier('auto', 'wifi')).toBe('high');
		expect(resolveTier('auto', 'mobile')).toBe('normal');
		expect(resolveTier('low', 'wifi')).toBe('low');
	});
	it('falls back from Original when the server refuses it', () => {
		expect(resolveTier('original', 'wifi', { originalAllowed: true })).toBe('original');
		expect(resolveTier('original', 'wifi', { originalAllowed: false })).toBe('high');
	});
	it('applies the Auto cap only to Auto', () => {
		expect(resolveTier('auto', 'wifi', { autoCap: 'normal' })).toBe('normal');
		expect(resolveTier('auto', 'mobile', { autoCap: 'high' })).toBe('normal');
		expect(resolveTier('high', 'wifi', { autoCap: 'low' })).toBe('high');
	});
	it('caps mobile data with the data saver', () => {
		expect(resolveTier('original', 'mobile', { dataSaver: true })).toBe('low');
		expect(resolveTier('high', 'wifi', { dataSaver: true })).toBe('high');
	});
	it('steps down one tier at a time', () => {
		expect([lowerTier('original'), lowerTier('high'), lowerTier('normal'), lowerTier('low')]).toEqual(['high', 'normal', 'low', null]);
	});
});

describe('labels', () => {
	it('uses the app wording', () => {
		expect(megabytesPerHour(256)).toBe(115);
		expect(dataPerHourLabel('high')).toBe('≈ 115 MB per hour');
		expect(dataPerHourLabel('low')).toBe('≈ 43 MB per hour');
		expect(dataPerHourLabel('original')).toBe('≈ 250–700 MB per hour');
		expect(dataPerHourLabel('original', 2600)).toBe('≈ 1.2 GB per hour');
		expect(choiceBitrateLabel('auto')).toBe('Adaptive');
		expect(choiceBitrateLabel('normal')).toBe('160 kbps');
		expect(choiceBitrateLabel('original')).toBe('Source');
		expect(choiceDescription('low')).toBe('Saves data. Fine for speech, earbuds and noisy places.');
		expect(sampleRateLabel(44100)).toBe('44.1 kHz');
		expect(sampleRateLabel(96000)).toBe('96 kHz');
	});
	it('describes what plays', () => {
		const high = fromStream({ tier: 'high', codec: 'AAC', bitrate_kbps: 256, sample_rate: 44100 }, 'high', 'auto', 'wifi');
		expect(badge(high)).toBe('AUTO · HIGH');
		expect(detail(high)).toBe('High · AAC 256 kbps · 44.1 kHz');
		expect(chipDetail(high)).toBe('AAC 256 kbps');
		expect(chipLabel(high)).toBe('AUTO · HIGH');
		expect(chipLabel(high, { short: true })).toBe('HIGH');
		expect(chipLabel(high, { switching: true })).toBe('SWITCHING');
		expect(chipLabel(null)).toBe('QUALITY');
		expect(reason(high)).toBeNull();
		expect(qualityIcon(high)).toBe('hq');

		const flac = fromStream({ tier: 'original', codec: 'FLAC', bitrate_kbps: 2116, sample_rate: 96000 }, 'original', 'original', 'wifi');
		expect(badge(flac)).toBe('LOSSLESS');
		expect(detail(flac)).toBe('Original · FLAC 96 kHz · 2116 kbps');
		expect(chipDetail(flac)).toBe('FLAC · 96 kHz');
		expect(qualityIcon(flac)).toBe('lossless');

		const old = fromStream(null, 'normal', 'normal', 'mobile');
		expect(detail(old)).toBe('Normal · AAC 160 kbps');
		expect(detail(fromStream(null, 'original', 'original', 'wifi'))).toBe('Original · checking the file…');
	});
	it('explains fallbacks', () => {
		const q = (f: object) => reason(fromStream(null, 'high', 'original', 'wifi', f));
		expect(q({ fellBack: true })).toBe("Original isn't allowed on this server, so High plays instead.");
		expect(q({ unplayable: 'ALAC' })).toBe("This browser can't play ALAC files, so High plays instead.");
		expect(q({ lowered: true })).toBe('Auto stepped down because the stream was stalling.');
		expect(q({ dataSaver: true })).toBe('Data saver keeps mobile data at Low.');
		expect(q({ saveData: true })).toBe('Your browser asked to save data.');
		expect(qualityIcon(fromStream(null, 'low', 'auto', 'mobile', { dataSaver: true }))).toBe('data-saver');
		expect(qualityIcon(fromStream(null, 'normal', 'auto', 'wifi', { lowered: true }))).toBe('trending-down');
	});
});

describe('browser helpers', () => {
	it('maps codecs to MIME types', () => {
		expect(codecMime('FLAC')).toBe('audio/flac');
		expect(codecMime('ALAC')).toBe('audio/mp4; codecs="alac"');
		expect(codecMime('Opus')).toBe('audio/ogg; codecs=opus');
		expect(codecMime('APE')).toBe('');
		expect(codecMime(undefined)).toBe('');
	});
	it('reads the network type', () => {
		expect(networkOf({ type: 'cellular' })).toBe('mobile');
		expect(networkOf({ type: 'wifi' })).toBe('wifi');
		expect(networkOf(undefined)).toBe('wifi');
	});
	it('migrates the old settings', () => {
		expect(migrateQuality({ wifiTier: 'high', mobileTier: 'normal' })).toEqual({ wifi: 'auto', mobile: 'auto' });
		expect(migrateQuality({ wifiTier: 'normal', mobileTier: 'high' })).toEqual({ wifi: 'normal', mobile: 'high' });
		expect(migrateQuality({})).toEqual({ wifi: 'auto', mobile: 'auto' });
	});
});
